#!/bin/bash
# 從 npm 下載 ccusage 原生執行檔一次，並核對 SHA-512。印出所在的資料夾。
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
echo "$vendor"
