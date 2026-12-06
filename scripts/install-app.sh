#!/bin/bash
# Install a built CopyCard .app as /Applications/拷卡.app (stable, no version suffix).
set -euo pipefail
cd "$(dirname "$0")/.."
source_app="${1:?用法: scripts/install-app.sh <已构建的 拷卡 .app 路径>}"
destination="/Applications/拷卡.app"
[[ -d "$source_app" ]] || { echo "找不到要安装的 App：$source_app" >&2; exit 2; }

if pgrep -f "$destination/Contents/MacOS/CopyCard" >/dev/null 2>&1; then
  echo "拷卡正在运行，请先退出后再安装。" >&2
  exit 1
fi

/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$source_app/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "$source_app" >/dev/null
rm -rf "$destination"
ditto "$source_app" "$destination"
xattr -dr com.apple.quarantine "$destination" 2>/dev/null || true
codesign --verify --deep --strict "$destination"
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$destination/Contents/Info.plist")"
build="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$destination/Contents/Info.plist")"
echo "已安装：$destination（版本 $version / $build）"
