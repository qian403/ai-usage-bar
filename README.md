# AI Usage Bar

macOS 選單列的 AI 工具用量儀表板。選單列顯示 Claude 5h 額度的已用百分比，點開看今天與全部時間的用量，統計視窗看全部時間總計、歷史、模型、專案與工作階段。

## 建置與啟動

需要 Apple Silicon、macOS 27、Xcode 27。

```sh
scripts/build.sh
open "build/AI Usage Bar.app"
```

第一次啟動會讀完所有歷史紀錄，約需一到兩分鐘，之後只讀新增的部分。選單列放不下時，macOS 會把圖示收進 `«`，按住 Command 可以把它拖到右邊。

測試：`swift test`

## 資料方案

內附 [ccusage](https://github.com/ccusage/ccusage) 的原生執行檔並讀它的 JSON，不自己解析：它不需要 node，支援 20 種工具，去重、fork 與計價規則也有人持續維護。

- `ToolAdapter`（`Sources/UsageCore/Adapters.swift`）：每個工具一個，說明資料位置、session 屬於哪個專案。ccusage 不支援的 VS Code Chat 在這裡自行解析。
- `ClaudeArchive`：Claude Code 紀錄的精簡副本，只有用量欄位。Claude Code 會把同一則回應寫進多個 session 檔，直接用 ccusage 會重複計算；副本統一了 id 才交給 ccusage，所以有些日子會比 `ccusage daily` 低。副本也保留已被刪除的 session 的用量。
- `UsageStore`：以「天、工具、session、模型」為單位快取。更新時只重讀最近一天。
- `OrcaQuota`：官方額度百分比，唯讀 Orca 的 `orca-usage-readings.json`。這是 Orca 的內部檔案，格式不符就不顯示；Codex 另有自己紀錄裡的快照，取較新的。沒有 Claude 5h 額度時，選單列標題退回估算費用。
- 更新由 FSEvents 觸發，最多每 60 秒一次。

費用是用公開 API 價格換算的估計值，不是訂閱帳單。`+` 表示有模型查不到公開價格，`—` 表示完全沒有價格。

## 隱私

- 不讀取 Keychain、token 或任何憑證檔。
- 唯一的對外連線是下載 [LiteLLM 公開價格表](https://github.com/BerriAI/litellm)，只在遇到沒有價格的模型時下載，每天最多一次。ccusage 一律以離線模式執行並關閉遙測。
- 快取在 `~/Library/Application Support/AIUsageBar`，不含對話內容。刪除 `usage.json` 會重建；刪除 `claude` 會失去已被清除的 session 用量。

## 更新 ccusage

同時改 `scripts/build.sh` 的 `version` 與 `sha`，以及 `UsageStore.engineVersion`。版本不同時 app 會自動重建快取。
