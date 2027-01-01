# AI Usage Bar

[English](README.md)

macOS 選單列的 AI 工具用量儀表板。選單列顯示正在使用的 Claude 帳號 5h 額度已用百分比，點開看今天與全部時間的用量。統計視窗的「總覽」由可以自己增減、排序與調整大小的卡片組成，其他頁面看各項明細。

## 安裝

需要 Apple Silicon 與 macOS 27。

### 下載

從 [Releases](../../releases) 下載 `AI-Usage-Bar.zip`，解壓縮後把 app 移到 `/Applications`。這個版本沒有經過 Apple 公證，第一次打開會被 macOS 擋下：到「系統設定」的「隱私權與安全性」按「強制打開」。有新版時面板會顯示版本號，按下去會打開下載頁。每次更新後都要再按一次「強制打開」，Keychain 的授權也要重新允許一次。不想略過這個檢查就自己建置。

### 自己建置

需要 Xcode 27。

```sh
scripts/install.sh
```

會建置、結束執行中的舊版、安裝到 `/Applications` 並啟動；更新時再執行一次，或按面板裡的「更新到最新版」：GitHub 的 main 比這個版本新時才會出現，會在當初建置的資料夾執行同一個腳本。那個資料夾有未 commit 的修改、有還沒推的 commit，或不在 main 時不會動它，並顯示原因。只想建置就用 `scripts/build.sh`，結果在 `build/`。「登入時啟動」只有安裝到 `/Applications` 後才能開。

第一次啟動會讀完所有歷史紀錄，約需一到兩分鐘；最近一週會先出現，其餘在背景補上，工具列的圓圈是進度。之後只讀新增的部分。選單列放不下時，macOS 會把圖示收進 `«`，按住 Command 可以把它拖到右邊；也可以再開一次 app，會直接打開統計視窗。

測試：`swift test`。推到 main 而且程式有改時，GitHub Actions 也會跑一次。

## 終端機狀態列

app 會把各帳號的額度寫到 `~/Library/Application Support/AIUsageBar/status.json`（沒有憑證；開啟「隱藏個人資訊」時也沒有 email）。內附的 `aiusage` 印出一行，例如 `you@ 5h 42% · 週 51%`，文字跟著 app 的語言；加 `--all` 列出全部帳號，加 `--others` 只列出其他帳號。讀數超過一天就不輸出。

```sh
"/Applications/AI Usage Bar.app/Contents/Helpers/aiusage"
```

`--others` 給 Claude Code 的 statusline 用：目前帳號的額度 Claude Code 自己會提供，這裡只補上其他帳號，包含 Codex 等其他家；沒有其他帳號時不輸出。「目前帳號」是呼叫它的那個工作階段所用的帳號，依繼承到的環境變數判斷，不讀 stdin：

1. `ANTHROPIC_BASE_URL` 指向閘道，而且 magpie 有這個工作階段（`CLAUDE_CODE_SESSION_ID`）的紀錄時，以它為準，因為實際帳號由 magpie 決定。它把請求轉給別家時，全部列出。
2. 沒有安裝 magpie、用的是其他閘道，或沒有經過閘道時，看 `CLAUDE_CONFIG_DIR` 裡的 `.claude.json`；沒有設定就看 `~/.claude.json`。
3. 都判斷不出來時，略過 app 認定正在使用的帳號。

在 Codex 執行的指令裡（有 `CODEX_THREAD_ID`），改看該工作階段記錄的帳號，其次是 `CODEX_HOME`（預設 `~/.codex`）登入的帳號；使用自訂供應商時全部列出。

## 語言

英文、臺灣正體中文、简体中文、日本語、한국어，預設跟隨系統，可以在設定裡改，立刻生效。譯文由 AI 產生；簡體中文、日文、韓文沒有經過母語者校對，歡迎修正。

翻譯都在 `Resources/Localizable.xcstrings`，用 Xcode 開啟：

- 新增語言：在 String Catalog 按「+」選語言，把每個字串翻完。語言選單、小工具與 `aiusage` 會自動出現這個語言，不用改程式。
- 新增字串：程式裡寫 `loc("English text")`，有參數就寫 `loc("Resets in %@", time)`，再到 String Catalog 加上同樣的 key 與各語言的翻譯。
- `swift test` 會檢查每個字串在每個語言都有翻譯、參數一致，而且程式裡沒有直接寫死的中文。

token 單位（K/M/B）與時長（5h、2h 13m）在每種語言都一樣，時間一律 24 小時制。`status.json` 與歷史紀錄裡的額度名稱（例如「每週」）是固定的代號，不翻譯。

## 小工具

桌面與通知中心的「額度」小工具：小尺寸顯示目前帳號，中尺寸最多四個帳號，各有 5h、每週的已用百分比與多久後重置。讀數超過一小時會變淡並標出時間；已過重置時間的顯示 `—`。沒有 5h 與每週額度的帳號不列入；Antigravity 依模型分開計算，顯示用得最多的那個。

- 小工具是 app extension（`Sources/AIUsageWidget`），一樣用 SwiftPM 建置：進入點改成系統的 `_NSExtensionMain`，再由 `scripts/build.sh` 包成 `.appex`，所以不需要 Xcode 專案。
- 系統要求它在沙盒裡執行。`Resources/Widget.entitlements` 只准它讀 `status.json`，不能連網，也碰不到憑證。這個 entitlement 不需要 App Group 或 provisioning profile，但不能上架 Mac App Store。
- 顯示的數字改變時由 app 通知更新，倒數由小工具自己排程。
- 只用 Apple Development 憑證簽章測試過；ad hoc 簽章能不能載入小工具沒有確認。

## 資料方案

內附 [ccusage](https://github.com/ccusage/ccusage) 的原生執行檔並讀它的 JSON，不自己解析：它不需要 node，支援 20 種工具，去重、fork 與計價規則也有人持續維護。

- `ToolAdapter`（`Sources/UsageCore/Adapters.swift`）：每個工具一個，說明資料位置、session 屬於哪個專案。ccusage 不支援的 VS Code Chat 在這裡自行解析。
- `ClaudeArchive`：Claude Code 紀錄的精簡副本，只有用量欄位。Claude Code 會把同一則回應寫進多個 session 檔，直接用 ccusage 會重複計算；副本統一了 id 才交給 ccusage，所以有些日子會比 `ccusage daily` 低。副本也保留已被刪除的 session 的用量。
- `ClaudeAttribution`：5 小時區間依帳號分開計算。設定資料夾分不出帳號（多個資料夾可能共用同一份紀錄），所以看每一則回應的證據：先看 magpie 閘道的請求紀錄（有安裝才讀），再看 Claude Code 自己寫的帳號與組織 UUID，經過其他閘道但沿用 Claude 登入的也算；這台 Mac 只登入過一個帳號時歸給它；都沒有就標「無法歸屬」。
- `CodexAttribution`：Codex 的 5h 區間也依帳號分開。看 Codex 建立工作階段時寫下的帳號 ID（`state_5.sqlite` 或紀錄檔第一行，2026 年 9 月以後才有），不看資料夾，因為 Orca 會把各帳號的紀錄都複製到 `~/.codex`。較早的紀錄在只出現過一個帳號時歸給它；經過自訂供應商的一律「無法歸屬」。ccusage 沒有 Codex 的區間報表，所以由每小時用量依同樣規則組成。有些 ChatGPT 方案只有每週額度，這時區間只代表用量，不對應額度。
- 每小時用量：讓想要的整點成為某個固定時區的午夜，用 ccusage 日報取得那之後的總量，相減得到（Claude 由程式從精簡副本計算），去重規則因此和其他畫面相同。OpenCode 資料庫太大，直接查詢後按當天總量縮放。
- 每日熱力圖：最近 53 週。選了帳號時只看 Claude，費用依該帳號當天的 token 比例分攤。顏色以第 95 百分位為最深，單一極端的日子才不會蓋過其他天。
- 登入提醒：需要重新登入或授權的帳號會列在面板下方。通知預設關閉，同一帳號的同一種問題只發一次，恢復後才重新計算。token 自然到期滿一天才通知，因為工具下次使用時會自己換新；被伺服器拒絕或需要授權的，持續 30 分鐘才通知。
- 服務狀態：`ServiceStatus.swift` 列出每一家的狀態頁與要看的項目，只看和寫程式有關的，例如 OpenAI 只看 Codex 與登入。
- 卡片拖曳：整頁是同一個 `Layout`，被拿起的卡片由它放在滑鼠的位置，其他卡片以 spring 動畫讓位。換到哪一格由 `OverviewLayout.slot` 逐一試算，選離卡片中心最近的。
- 總覽版面：`OverviewLayout` 存在 app 的偏好設定，不認得的卡片會略過，其他照常。新增一種卡片：在 `CardKind` 加一個 case，再到 `OverviewCardView` 接上畫面。
- 選單列圖示：`MenuIcon` 是設定，`MenuIcons` 負責符號、圓環與匯入的圖片。匯入時縮成高 18 點的 PNG，存在 `~/Library/Application Support/AIUsageBar/menu-icon.png`，之後不讀原檔。沒有文字可顯示時一定顯示圖示。
- 選單列與面板：`MenuText` 是圖示旁的文字，`PanelLayout` 是點開後的區塊，都存在 app 的偏好設定，在設定的「選單列」與「面板」調整。文字只在資料或設定改變時重算，放不下時從後面整項拿掉。隱藏的區塊不計算；隱藏「app 更新」時也不檢查新版。
- 工作階段消耗異常：這個小時的費用超過最近 14 天同一工具「每個工作階段每小時」第 95 百分位的兩倍，而且至少 $1；樣本不到 50 筆不判斷。
- 額度歷史：`quota-history.jsonl`，只在數值改變時寫入，保留 180 天、最多 5 萬筆。
- 每次 commit 的費用：`RepoLocator` 把工作目錄對到 repo，子資料夾算上層的 repo，worktree 算主 repo；已刪除的 Orca、Codex、Cursor worktree 依路徑裡的 repo 名稱對應，同名的 repo 有兩個以上就不猜。對不到的用量另外列出，不算進平均。只算擁有者自己的 commit（所有分支，不含 merge，rebase 的複本只算一次），從該 repo 第一天有用量起算。只執行 `git log` 與讀取 `user.name`、`user.email`。
- 快取命中率：cache read 除以 input、cache write、cache read 的總和。VS Code Chat 的紀錄沒有快取欄位，不列入。有些模型供應商不回報快取，會顯示得比實際低。
- 每週摘要：週一早上九點後發一次，當時沒開機就在那週開機後補發。比較的是 token 數。
- 平均節奏：一天以上的額度才顯示。供應商有給區間起點就用它，沒有的話月額度從重置時間往回算一個月。
- `UsageStore`：以「天、工具、session、模型」為單位快取。更新時只重讀最近一天。
- Claude 桌面版的本機工作階段（`audit.jsonl`）也自行解析，沒有費用資料。
- 更新由 FSEvents 觸發，只重讀有變動的工具，時機見[耗電](#耗電)。

方案月費內建公開價格，2026-12-25 查證自 [Claude](https://claude.com/pricing) 與 [ChatGPT](https://learn.chatgpt.com/docs/pricing)：Claude Pro $20、Max $100、Ultra $200、Team $25 或 $125（依席位）；ChatGPT Go $8、Plus $20、Business $25。都是美元、月繳、未稅。ChatGPT Pro 有三級價格、無法從登入資料分辨，所以不帶預設值。在帳號上按右鍵可以改月費。

費用是用公開 API 價格換算的估計值，不是訂閱帳單。`+` 表示有模型查不到公開價格，`—` 表示完全沒有價格。

## 耗電

所有定期工作共用一個計時器（`Cadence`），看有沒有人在看、有沒有接電源決定多久醒來一次：

| | 重讀有變動的紀錄 | 查額度與登入 |
|---|---|---|
| 面板或視窗看得到 | 1 分鐘（低電量模式 3 分鐘） | 1 分鐘看一次有沒有到期 |
| 看不到，接電源 | 15 分鐘 | 5 分鐘 |
| 看不到，用電池 | 30 分鐘 | 10 分鐘 |
| 看不到，低電量模式 | 60 分鐘 | 30 分鐘 |
| 螢幕鎖定、關閉或切換使用者 | 暫停；開了異常消耗通知才照上面的間隔 | 暫停；開了額度或登入通知才每 15 分鐘以上查一次 |

- 紀錄沒有變動就不讀；Claude 的紀錄檔有變動但沒有新的用量時，也不跑 ccusage。打開面板或視窗時，有還沒讀的變動會立刻補上。
- 選單列有顯示費用或 token 時，看不到畫面的重讀間隔縮短為三分之一。
- 額度的重置時間一到就醒來更新，不受上表限制（暫停時除外）。
- 視窗被完全遮住也算看不到，畫面不再隨時間重算。
- 過去的小時不會再變：熱力圖、Codex 區間與單日每小時的用量，只重讀上次之後的小時。熱力圖每次會先核對最近一天的總量，對不起來才整段重讀。
- 「今日」從當地 0:00 算起；「24 小時」從 24 小時前所在的整點算到現在（ccusage 只能從整點切，所以最多會多算不到一小時）。兩者共用算好的小時，看「24 小時」時才讀昨天的部分，紀錄沒變就不跑 ccusage。
- 每小時的用量只在畫面真的顯示熱力圖時才補，最多每小時一次。
- 更新時，ccusage 只讀今天的 Claude 紀錄；5 小時區間只讀最近 8 天，這段期間若一直沒有空檔才讀更早的。
- repo 的分支與設定都沒變就不重跑 git。

## 額度來源

每個工具依序嘗試，畫面會標出數字來自哪一層、多久以前。任何一層不存在都不影響其他部分。

1. 即時：用該工具自己在本機的登入，向它自己的供應商查詢。
2. 工具自己的快照：Claude Code 的 `~/.claude.json`、Codex session 紀錄裡的 `rate_limits`、Windsurf 的方案快取。
3. 其他 app 的快取：Orca 的 `orca-usage-readings.json`、Claude 桌面版的 `plan-usage-history.json`（只用在組織 ID 相同的帳號）。只當備援。

| 帳號 | 憑證來源 | 端點 | 官方公開 |
|---|---|---|---|
| Claude | Keychain `Claude Code-credentials*` | `api.anthropic.com/api/oauth/usage` | 否 |
| Codex / ChatGPT | `~/.codex/auth.json` 等 | `chatgpt.com/backend-api/wham/usage` | 否 |
| GitHub Copilot | Keychain `gh:github.com`、Kilo 的登入檔 | `api.github.com/copilot_internal/user` | 否 |
| Cursor | Cursor 的 `state.vscdb` | `cursor.com/api/usage-summary` | 否 |
| Ollama Cloud | OpenCode 的登入檔 | `ollama.com/api/balance` | [是](https://docs.ollama.com/api/balance) |
| OpenCode Go | Kilo 或 OpenCode 的登入檔 | `opencode.ai/zen/go/v1/usage` | 否 |
| Kilo | `~/.local/share/kilo/auth.json` | `app.kilo.ai/api/trpc` | 否 |
| Antigravity | 不接觸憑證 | 執行官方指令 `agy usage --json` | [是](https://antigravity.google/docs/cli/commands/usage/) |

未公開的端點隨時可能失效，失效時該帳號會顯示原因，其他部分照常運作。

帳號以「email 加組織」辨識：同一個人在同一組織的登入會合併成一列，只查一次；同一個 email 的團隊與個人方案額度不同，會分開列並加上組織名稱。Claude 的 email 來自各設定資料夾的 `.claude.json`：`~/.claude`、`~/.config/claude`、`~/.claude-work` 這類放在家目錄且以 `.claude` 開頭的資料夾，以及有安裝時的 Orca 與 magpie。對不到設定資料夾、又超過 30 天沒更新的登入收在「已不使用」。

端點與欄位參考 [CodexBar](https://github.com/steipete/CodexBar)（MIT，Copyright (c) 2026 Peter Steinberger），程式是另外寫的。帳號辨識規則參考 [claude-swap](https://github.com/realiti4/claude-swap)（MIT）與 [ClaudeBar](https://github.com/tddworks/ClaudeBar)（Apache-2.0）的做法；額度通知、用量上升時加快更新、用完時間預測參考 ClaudeBar，重開 app 顯示視窗參考 [Claude-Usage-Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker)（MIT），隱藏個人資訊參考 CodexBar。都只參考做法，沒有使用它們的程式碼。

## 隱私與憑證

- 其他工具的憑證只讀不寫，不刷新 token。過期就顯示「需要重新登入」，請回原工具登入。
- 憑證只存在記憶體，只送到發行它的供應商。網址寫死在程式裡，不跟隨重新導向。
- Keychain 項目要按下「授權讀取」才會讀，由 macOS 詢問是否允許。背景更新不會跳視窗。選「永遠允許」之後才能自動更新；其他工具建立的項目可能連續問兩次，每一次都要選「永遠允許」，沒有完全生效時會顯示「只允許了這一次」。授權綁在簽章上，`scripts/build.sh` 會自動用鑰匙圈裡的 Apple Development 憑證，重新 build 後授權仍然有效。沒有憑證時改用 ad hoc 簽章，每次 build 都要再允許一次。用 `SIGN_IDENTITY` 可以指定別的憑證。
- 同一帳號最多每 10 分鐘查一次，用量正在上升時 5 分鐘，打開畫面時超過 2 分鐘的就先更新；失敗會退避到最長 1 小時。
- 打開面板會查詢全部帳號；背景只查 Claude 與 Codex；開了登入通知，或選單列有顯示其他家或「最緊的額度」（文字或圓環圖示），才每小時多查一次需要的那幾家。
- 快取在 `~/Library/Application Support/AIUsageBar`，不含對話內容或憑證。刪除 `usage.json` 會重建；刪除 `claude` 會失去已被清除的 session 用量。

### 自訂服務商

在設定的「自訂服務商」加入相容 OpenAI 格式的服務商，餘額顯示在帳號額度頁。

- API key 只存在這台 Mac 的 Keychain，項目名稱是 `tw.chien.ai-usage-bar.custom-provider`。刪除服務商會一併刪掉。名稱、網址與格式存在 app 的偏好設定。
- key 只送到它儲存時的那個主機。換了主機要重新輸入，即使偏好設定被其他程式改掉也一樣。一律 https，只有 `localhost`、`127.0.0.1` 與 `::1` 可以用 http，而且不經過代理伺服器。不跟隨任何重新導向。
- 錯誤只顯示種類，不顯示伺服器的訊息。診斷資訊只有格式與狀態，沒有名稱與網址。
- 只在帳號額度頁開著時查詢，最多每 10 分鐘一次，失敗會退避到最長 1 小時。
- 自動偵測先看主機名稱，看不出來就在同一個主機上逐一試下面的端點。

| 格式 | 端點 | 依據 |
|---|---|---|
| OpenRouter | `/api/v1/credits`，不能查帳戶時改用 `/api/v1/key` | [credits](https://openrouter.ai/docs/api/api-reference/credits/get-credits)、[key](https://openrouter.ai/docs/api/reference/limits) |
| DeepSeek | `/user/balance` | [官方文件](https://api-docs.deepseek.com/api/get-user-balance) |
| Moonshot / Kimi | `/v1/users/me/balance` | [國際站](https://platform.kimi.ai/docs/api/balance)、[中國站](https://platform.kimi.com/docs/api/balance) |
| SiliconFlow | `/v1/user/info` | [官方文件](https://docs.siliconflow.com/en/api-reference/userinfo/get-user-info)，沒有寫幣別，所以不標 |
| one-api / new-api | `/v1/dashboard/billing/subscription` 與 `usage` | 沒有文件，依據 [one-api](https://github.com/songquanpeng/one-api/blob/main/controller/billing.go) 與 [new-api](https://github.com/QuantumNous/new-api/blob/main/controller/billing.go) 的原始碼 |
| one-api / new-api（帳號） | `/api/user/self`，要用系統存取權杖，不是 `sk-` 開頭的 key | [new-api 文件](https://doc.newapi.pro/api/fei-user/) |
| 自訂 | 自己填，欄位路徑例如 `data.items.0.balance` | |

## 對外連線

除了上面各帳號的額度端點與自訂服務商，只有這些。除了 `git fetch`，都是不帶憑證、Cookie、帳號或用量資料的 GET。狀態頁不跟隨重新導向。

- [LiteLLM 公開價格表](https://github.com/BerriAI/litellm)：遇到沒有價格的模型才下載，每天最多一次。ccusage 一律以離線模式執行並關閉遙測。
- 官方狀態頁：只查設定裡「服務狀態」勾選的，沒有改過的服務預設只勾這台 Mac 用得到的（最近 30 天有用量，或有還能用的登入）；關閉「服務狀態」就完全不連線。Cursor 與 Grok 共用同一頁，勾其中一個就會讀。畫面開著時每 10 分鐘最多一次，看不到時每 30 分鐘，失敗會退避到最長 1 小時。帳號額度頁最上面固定顯示摘要，總覽可以加入「服務狀態」卡片；選單列面板只在有事件時顯示。讀取失敗或尚未檢查的服務另外計算，不算正常。
- 自己建置的版本在原始碼資料夾執行 `git fetch`，畫面開著時每小時一次，看不到時每 6 小時，用你平常的 git 登入。
- 發布版改為從 `api.github.com` 讀最新的版本號，間隔相同，不跟隨重新導向。在設定的「面板」隱藏「app 更新」，兩種版本都不再自動檢查，但設定裡的「檢查更新」仍可手動檢查。

| 服務 | 網址 |
|---|---|
| Claude | `https://status.claude.com/api/v2/summary.json` |
| OpenAI | `https://status.openai.com/api/v2/summary.json` |
| GitHub Copilot | `https://www.githubstatus.com/api/v2/summary.json` |
| Cursor、Grok | `https://status.x.ai/api/compat/summary.json` |
| Kilo | `https://status.kilo.ai/api/v2/summary.json` |
| Windsurf | `https://status.windsurf.com/api/v2/summary.json` |
| OpenCode | `https://status.opencode.ai/api/status` |

Cursor 的狀態頁已搬到 x.ai，`status.cursor.com` 會轉到上面的網址。Antigravity 與 Ollama 沒有找到官方狀態頁，所以不顯示。

設定裡的「複製診斷資訊」只複製到剪貼簿，不會上傳。內容是版本、各工具與帳號（用編號）的狀態、服務狀態、設定與最近的錯誤，名稱、email、專案、路徑與憑證都會遮掉。

## 更新 ccusage

同時改 `scripts/ccusage.sh` 的 `version` 與 `sha`，以及 `UsageStore.engineVersion`。版本不同時 app 會自動重建快取。

## 發布

推送 `v1.2.3` 這樣的 tag，GitHub Actions 就會測試、建置、用 ad hoc 簽章並建立 Release。不要用 Apple Development 憑證簽給別人用的版本：Gatekeeper 一樣會擋，而且簽章裡有開發者的姓名。要讓別人直接打開，需要付費的 Apple Developer Program、Developer ID 憑證與公證。

## 授權

[MIT](LICENSE)。內附的 ccusage 執行檔也是 MIT（Copyright (c) 2025 ryoppippi），授權全文在 app 的 `Contents/Resources/ccusage-LICENSE.txt`。本專案和上面提到的各家公司沒有關係。
