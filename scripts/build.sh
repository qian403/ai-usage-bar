#!/bin/bash
# 建置 build/AI Usage Bar.app。
set -euo pipefail
cd "$(dirname "$0")/.."

vendor=$(scripts/ccusage.sh)

# Keychain 的授權綁在簽章上。用憑證簽章，重新 build 後授權仍然有效；ad hoc 簽章每次都會變。
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)}
if [ -z "$identity" ]; then
  identity=-
  echo "找不到 Apple Development 憑證，改用 ad hoc 簽章，重新 build 後要再授權一次 Keychain" >&2
fi

swift build -c release
# 在暫存目錄組裝與簽章：Documents 若由 iCloud 管理，會加上讓 codesign 失敗的延伸屬性。
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/AI Usage Bar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp .build/release/AIUsageBar "$app/Contents/MacOS/"
cp "$vendor/package/bin/ccusage" .build/release/aiusage "$app/Contents/Helpers/"
cp "$vendor/package/LICENSE" "$app/Contents/Resources/ccusage-LICENSE.txt"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp Resources/Info.plist "$app/Contents/"
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$app/Contents/Resources"
widget="$app/Contents/PlugIns/AIUsageWidget.appex"
mkdir -p "$widget/Contents/MacOS" "$widget/Contents/Resources"
cp .build/release/AIUsageWidget "$widget/Contents/MacOS/"
cp Resources/Widget-Info.plist "$widget/Contents/Info.plist"
cp -R "$app/Contents/Resources/"*.lproj "$widget/Contents/Resources/"
# 發布時由 tag 決定版本，自己建置的用最近的 tag，都沒有就維持 Info.plist 的。小工具的版本要和 app 相同。
tag=$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)
version=${VERSION:-${tag#v}}
if [ -n "$version" ]; then
  for plist in "$app/Contents/Info.plist" "$widget/Contents/Info.plist"; do
    plutil -replace CFBundleShortVersionString -string "$version" "$plist"
    plutil -replace CFBundleVersion -string "$version" "$plist"
  done
fi
# 自己建置的版本記下原始碼的位置與 commit，選單裡的更新才知道從哪裡拉。
if [ -z "${VERSION:-}" ] && commit=$(git rev-parse HEAD 2>/dev/null); then
  plutil -insert SourceFolder -string "$PWD" "$app/Contents/Info.plist"
  plutil -insert SourceCommit -string "$commit" "$app/Contents/Info.plist"
fi
codesign --force --sign "$identity" "$app/Contents/Helpers/"*
# 小工具一定要在沙盒裡，系統才會載入。只准讀 status.json，不能連網。
codesign --force --sign "$identity" --entitlements Resources/Widget.entitlements "$widget"
codesign --force --sign "$identity" "$app"
mkdir -p build
rm -rf "build/AI Usage Bar.app"
mv "$app" build/
echo "$PWD/build/AI Usage Bar.app"
