#!/bin/bash
# 建置並安裝到「應用程式」資料夾，然後啟動。
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh
app="/Applications/AI Usage Bar.app"
# 等舊的真的結束才換檔，否則 open 只會喚醒正在結束的那一個。
pkill -x AIUsageBar || true
for _ in {1..50}; do pgrep -x AIUsageBar >/dev/null || break; sleep 0.2; done
if pgrep -x AIUsageBar >/dev/null; then echo "舊的 AI Usage Bar 沒有結束，請先手動結束" >&2; exit 1; fi
# 用搬移而不是複製，免得同一個 app 有兩份，登入時啟動會指到 build/ 的那份。
rm -rf "$app"
mv "build/AI Usage Bar.app" "$app"
open "$app"
echo "$app"
