# AI Usage Bar

[臺灣正體中文](README.zh-TW.md)

A macOS menu bar dashboard for your AI coding tools. The menu bar shows how much of your current Claude account's 5h quota is used. Click it for today's usage, every account's remaining quota and all-time totals.

## Features

- **Usage and cost** by day, tool, model, project and session, with daily and hourly heatmaps. Costs are estimates based on public API prices, not your subscription bill.
- **Quotas for every account**: 5h, weekly and monthly limits, an even-pace marker, and a forecast of when you will run out.
- **5h windows per account** for Claude and Codex, even when several accounts share one folder. Usage that cannot be traced to an account is labeled "Unattributed" rather than guessed.
- **A customizable overview** built from cards you can add, resize and drag.
- **A customizable menu bar.** In Settings, pick the icon (a built-in one, any SF Symbol, your own image, or a ring showing the tightest quota), choose the text beside it (today's cost or tokens, the tightest quota, any account's quota, or nothing) and show, hide, reorder or condense each section of the panel.
- **Efficiency**: cost per commit for each repo, and cache hit rate.
- **Widgets** for the desktop and Notification Center, and a one-line `aiusage` command for terminal status lines.
- **Optional notifications** for quota levels, expired sign-ins, unusual session spending and a weekly digest. All are off by default.
- **Service status** from official status pages, summarized on the accounts page and in an optional overview card, with incidents also in the panel. Choose which services to watch, or turn it off, in Settings.
- English, 臺灣正體中文, 简体中文, 日本語 and 한국어.

## Supported tools

| Data | Tools |
|---|---|
| Usage | Claude Code, Codex, OpenCode, Kilo, Antigravity, pi, oh-my-pi, Gemini CLI, GitHub Copilot CLI, Grok, ZCode, VS Code Chat, Claude Desktop local sessions, and other tools that ccusage detects |
| Quotas | Claude, Codex / ChatGPT, GitHub Copilot, Cursor, Antigravity, Ollama Cloud, OpenCode Go, Kilo, Windsurf |

Tools you do not have are skipped. Orca and magpie are read if installed, but not required.

## Install

Requires Apple Silicon and macOS 27.

### Download

Get `AI-Usage-Bar.zip` from [Releases](../../releases), unzip it and move the app to `/Applications`.

These builds are **not notarized by Apple**, so macOS blocks the first launch. Open System Settings > Privacy & Security and click **Open Anyway**. When a newer release is out, the panel shows its version; click it to open the download page. After each update you need to click **Open Anyway** again, and macOS asks for Keychain access again. If you would rather not bypass that check, build the app yourself.

### Build from source

Requires Xcode 27.

```sh
scripts/install.sh
```

This builds the app, quits any running copy, installs it to `/Applications` and opens it. Run it again to update, or click **Update to the latest version** in the panel, which appears when `main` on GitHub is newer than your build. That runs the same script in the folder you built from. If that folder has uncommitted changes, unpushed commits or another branch checked out, it is left alone and the panel shows why. `scripts/build.sh` only builds, into `build/`. Both use your Apple Development certificate if you have one, so Keychain permissions survive rebuilds; otherwise they sign ad hoc.

The first launch reads your full history, which can take a minute or two. The latest week appears first.

If the icon does not fit in the menu bar, macOS hides it behind `«`. Open the app again to go straight to the statistics window.

## Privacy

Everything is computed on your Mac. There is no server, no account and no telemetry.

**Copy diagnostics** in Settings puts a text report on the clipboard and sends it nowhere. It lists versions, tools, account states by number, service status, settings and recent errors. Names, emails, projects, paths and credentials are removed.

**What stays local.** The cache in `~/Library/Application Support/AIUsageBar` holds token counts, costs, session IDs, project paths and account emails. It never holds conversation content or credentials.

**Credentials** of other tools are read only to ask each provider for your quota. They are kept in memory, sent only to the provider that issued them, and never written or refreshed. If a sign-in has expired, sign in again in the original tool. Keychain items are read only after you click **Allow access**, and macOS asks you to confirm.

**Quota requests.** Each account is checked at most every 10 minutes, or every 5 while usage is rising; opening the panel refreshes anything older than 2 minutes. In the background only Claude and Codex are checked, unless sign-in notifications are on or the menu bar shows another provider or the tightest quota (as text or as the ring icon), which adds an hourly check; opening the panel checks every account.

| Account | Credential source | Endpoint | Documented |
|---|---|---|---|
| Claude | Keychain `Claude Code-credentials*` | `api.anthropic.com/api/oauth/usage` | No |
| Codex / ChatGPT | `~/.codex/auth.json` and similar | `chatgpt.com/backend-api/wham/usage` | No |
| GitHub Copilot | Keychain `gh:github.com`, Kilo sign-in file | `api.github.com/copilot_internal/user` | No |
| Cursor | Cursor's `state.vscdb` | `cursor.com/api/usage-summary` | No |
| Ollama Cloud | OpenCode sign-in file | `ollama.com/api/balance` | [Yes](https://docs.ollama.com/api/balance) |
| OpenCode Go | Kilo or OpenCode sign-in file | `opencode.ai/zen/go/v1/usage` | No |
| Kilo | `~/.local/share/kilo/auth.json` | `app.kilo.ai/api/trpc` | No |
| Antigravity | None | Runs the official `agy usage --json` | [Yes](https://antigravity.google/docs/cli/commands/usage/) |

Undocumented endpoints can stop working at any time. When one does, that account shows the reason and everything else keeps working.

**Energy.** While the panel and window are hidden, changed logs are read at most every 15 minutes (30 on battery, 60 in Low Power Mode), or three times as often if the menu bar shows cost or tokens. Work pauses while the screen is locked or off, except what the notifications you turned on need. Opening the panel catches up right away.

**Custom providers.** Add any OpenAI-compatible provider in Settings to see its balance next to your other accounts. OpenRouter, DeepSeek, Moonshot / Kimi, SiliconFlow and one-api / new-api relays are built in; for others, enter an endpoint path and the JSON fields to read. The API key is stored only in your Mac's Keychain, under `tw.chien.ai-usage-bar.custom-provider`, and removed when you delete the provider. It is sent only to the host it was saved for, over HTTPS (plain HTTP is allowed for localhost only), and redirects are never followed. Balances are checked only while the account quota page is open, at most every 10 minutes.

**Other requests.** Except for `git fetch`, these are plain GETs with no credentials, cookies, account or usage data:

- The [LiteLLM price list](https://github.com/BerriAI/litellm) on `raw.githubusercontent.com`, at most once a day and only when a model has no known price.
- Status pages of the services checked in Settings (by default, the ones you use), at most every 10 minutes, or 30 while nothing is open: `status.claude.com`, `status.openai.com`, `www.githubstatus.com`, `status.x.ai` (Cursor and Grok), `status.kilo.ai`, `status.windsurf.com` and `status.opencode.ai`.

- For builds made from source, `git fetch` in the source folder once an hour, or every 6 hours while nothing is open, using your own git sign-in.
- For release builds, the latest version number from `api.github.com`, on the same schedule. Hiding **App updates** from the panel in Settings stops the automatic checks; **Check for updates** in Settings still works.

Redirects are never followed for quota or status requests. The bundled ccusage runs offline with telemetry disabled.

## Terminal status line

```sh
"/Applications/AI Usage Bar.app/Contents/Helpers/aiusage"
```

prints one line, such as `you@ 5h 42% · wk 51%`, in the app's language. Add `--all` for every account. Add `--others` for every account except the one used by the Claude Code or Codex session that runs it, which suits Claude Code's `statusLine`. Readings older than a day are left out.

## Languages

The app follows the system language, or you can pick one in Settings. Translations are AI-generated. Simplified Chinese, Japanese and Korean have not been reviewed by native speakers, so corrections are welcome.

All text lives in `Resources/Localizable.xcstrings`. To add a language, open it in Xcode, click **+**, pick the language and translate every string. The language menu, widgets and `aiusage` pick it up without code changes. `swift test` fails if any string lacks a translation in any language.

In code, write `loc("Resets in %@", time)` and add the same key to the catalog.

## Development

```sh
swift test
```

The app is a Swift package with no Xcode project and no package dependencies. `Sources/UsageCore` holds the data code, `AIUsageBar` the app, `AIUsageWidget` the widgets and `aiusage` the command. Most usage parsing is left to [ccusage](https://github.com/ccusage/ccusage), which `scripts/ccusage.sh` downloads from npm and verifies by hash. Design notes, including how usage is matched to accounts, are in the [Chinese README](README.zh-TW.md#資料方案), and code comments are in Chinese.

Pushing a tag such as `v1.2.3` builds the app and creates a GitHub release.

## Credits

- [ccusage](https://github.com/ccusage/ccusage) (MIT, Copyright (c) 2025 ryoppippi) is bundled as a binary. Its license is included in the app.
- [CodexBar](https://github.com/steipete/CodexBar) (MIT) was the reference for quota endpoints and hiding personal info.
- [ClaudeBar](https://github.com/tddworks/ClaudeBar) (Apache-2.0), [claude-swap](https://github.com/realiti4/claude-swap) (MIT) and [Claude-Usage-Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker) (MIT) inspired account matching, alerts, forecasts and reopening behavior.

Apart from the ccusage binary, no code from these projects is included. This project is not affiliated with any of the companies whose tools it supports.

## License

[MIT](LICENSE)
