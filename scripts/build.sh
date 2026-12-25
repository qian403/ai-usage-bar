#!/bin/bash
# 建置 build/AI Usage Bar.app。ccusage 原生執行檔從 npm 下載一次，並核對 SHA-512。
set -euo pipefail
cd "$(dirname "$0")/.."

version=20.1.4
case "$(uname -m)" in
  arm64)  arch=arm64; sha=VUnr7mr0JSeR0/ji9C2esWqUP5yI9iKDCjn00uoHQw7FJFzoMHNQtxECpYj2LXrfjWCg2zf2fMhDbJL2p+I3Yg== ;;
  *) echo "目前只支援 Apple Silicon" >&2; exit 1 ;;
esac
grep -q "engineVersion = \"$version\"" Sources/UsageCore/UsageStore.swift

vendor=.build/ccusage-$version
if [ ! -x "$vendor/package/bin/ccusage" ]; then
  mkdir -p "$vendor"
  curl -fsSL "https://registry.npmjs.org/@ccusage/ccusage-darwin-$arch/-/ccusage-darwin-$arch-$version.tgz" -o "$vendor/package.tgz"
  [ "$(openssl dgst -sha512 -binary "$vendor/package.tgz" | openssl base64 -A)" = "$sha" ] || { echo "ccusage 雜湊不符" >&2; rm "$vendor/package.tgz"; exit 1; }
  tar -xzf "$vendor/package.tgz" -C "$vendor"
fi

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
# 發布時由 tag 決定版本。小工具的版本要和 app 相同。
if [ -n "${VERSION:-}" ]; then
  for plist in "$app/Contents/Info.plist" "$widget/Contents/Info.plist"; do
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$plist"
  done
# 自己建置的版本記下原始碼的位置與 commit，選單裡的更新才知道從哪裡拉。
elif commit=$(git rev-parse HEAD 2>/dev/null); then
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
