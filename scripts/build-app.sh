#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo 'Expected debug or release' >&2; exit 2;; esac
swift build -c "$configuration"
binary_directory="$(swift build -c "$configuration" --show-bin-path)"
bundle="artifacts/拷卡.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$binary_directory/CopyCard" "$bundle/Contents/MacOS/CopyCard"
cp scripts/Info.plist "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
plutil -lint "$bundle/Contents/Info.plist"
echo "$PWD/$bundle"
