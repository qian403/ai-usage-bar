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
- Claude 桌面版的本機工作階段（`audit.jsonl`）也自行解析，沒有費用資料。
- 更新由 FSEvents 觸發，最多每 60 秒一次。

費用是用公開 API 價格換算的估計值，不是訂閱帳單。`+` 表示有模型查不到公開價格，`—` 表示完全沒有價格。

## 額度來源

每個工具依序嘗試，畫面會標出數字來自哪一層、多久以前。任何一層不存在都不影響其他部分。

1. 即時：用該工具自己在本機的登入，向它自己的供應商查詢。
2. 工具自己的快照：Claude Code 的 `~/.claude.json`、Codex session 紀錄裡的 `rate_limits`、Windsurf 的方案快取。
3. 其他 app 的快取：Orca 的 `orca-usage-readings.json`。只當備援。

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

端點與欄位參考 [CodexBar](https://github.com/steipete/CodexBar)（MIT，Copyright (c) 2026 Peter Steinberger），程式是另外寫的。

## 隱私與憑證

- 憑證只讀不寫，不刷新 token。過期就顯示「需要重新登入」，請回原工具登入。
- 憑證只存在記憶體，只送到發行它的供應商。網址寫死在程式裡，不跟隨重新導向。
- Keychain 項目要按下「授權讀取」才會讀，由 macOS 詢問是否允許。背景更新不會跳視窗。選「永遠允許」之後才能自動更新；重新 build 後簽章改變，需要再允許一次。
- 同一帳號最多每 10 分鐘查一次，失敗會退避到最長 1 小時。
- 其餘對外連線只有 [LiteLLM 公開價格表](https://github.com/BerriAI/litellm)，遇到沒有價格的模型才下載，每天最多一次。ccusage 一律以離線模式執行並關閉遙測。
- 快取在 `~/Library/Application Support/AIUsageBar`，不含對話內容或憑證。刪除 `usage.json` 會重建；刪除 `claude` 會失去已被清除的 session 用量。

## 更新 ccusage

同時改 `scripts/build.sh` 的 `version` 與 `sha`，以及 `UsageStore.engineVersion`。版本不同時 app 會自動重建快取。
