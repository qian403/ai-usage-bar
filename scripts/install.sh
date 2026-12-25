#!/bin/bash
# 建置並安裝到「應用程式」資料夾，然後啟動。
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh
name="AI Usage Bar"
pkill -x AIUsageBar || true
# 用搬移而不是複製，免得同一個 app 有兩份，登入時啟動會指到舊的那份。
rm -rf "/Applications/$name.app"
mv "build/$name.app" /Applications/
open "/Applications/$name.app"
