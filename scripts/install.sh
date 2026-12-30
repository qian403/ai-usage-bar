#!/bin/bash
# 建置並安裝到「應用程式」資料夾，然後啟動。
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh
app="/Applications/AI Usage Bar.app"
# 等舊的真的結束才換檔，否則 open 只會喚醒正在結束的那一個。
# -a：由 app 自己執行更新時，它是這個腳本的上層行程，預設會被略過。
pkill -a -x AIUsageBar || true
for _ in {1..50}; do pgrep -a -x AIUsageBar >/dev/null || break; sleep 0.2; done
if pgrep -a -x AIUsageBar >/dev/null; then echo "舊的 AI Usage Bar 沒有結束，請先手動結束" >&2; exit 1; fi
# 用搬移而不是複製，免得同一個 app 有兩份，登入時啟動會指到 build/ 的那份。
# 舊版先移到旁邊，換檔失敗就放回去。
old=$(mktemp -d)/old.app
if [ -e "$app" ] && ! mv "$app" "$old"; then
  open "$app"
  echo "error: 無法移開 /Applications 裡的舊版" >&2
  exit 1
fi
if ! mv "build/AI Usage Bar.app" "$app"; then
  rm -rf "$app"
  if [ -e "$old" ]; then mv "$old" "$app"; open "$app"; fi
  echo "error: 無法安裝到 /Applications，已放回舊版" >&2
  exit 1
fi
rm -rf "$(dirname "$old")"
# build/ 若在 iCloud 同步的資料夾裡，app 會被加上這個屬性，讓嚴格的簽章檢查失敗。
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
# 最後一行是安裝的位置，app 用它判斷有沒有裝完，所以要在啟動前印出來。
echo "$app"
open "$app"
