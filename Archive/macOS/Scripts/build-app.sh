#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in
  release) name="布洛" ;;
  debug) name="布洛调试版" ;;
  *) echo "仅支持 release 或 debug" >&2; exit 2 ;;
esac
swift build -c "$configuration" --product Bro
binary="$(swift build -c "$configuration" --show-bin-path)/Bro"
output="${BRO_BUILD_DIR:-$PWD/Build}"
mkdir -p "$output"
app="$output/$name.app"
if [[ -e "$app" && ! -f "$app/Contents/MacOS/Bro" ]]; then
  echo "目标位置已有其他文件，已停止。" >&2
  exit 1
fi
stage="$(mktemp -d "$PWD/.build/app.XXXXXXXX")"
swift Scripts/draw-icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$stage/AppIcon.icns"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/history.cjs "$app/Contents/Resources/history.cjs"
cp Resources/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.tongzhuo.workspace "$app/Contents/Info.plist"
if [[ "$configuration" == "debug" ]]; then
  plutil -replace CFBundleIdentifier -string com.tongzhuo.workspace.debug "$app/Contents/Info.plist"
  plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
fi
cp "$stage/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp Scripts/install-update.py "$app/Contents/Resources/install-update.py"
cp "$binary" "$app/Contents/MacOS/Bro"
if [[ "$configuration" == "release" ]]; then
  # 去掉符号表内的开发者目录。保留 Swift 构建目录的原始文件，便于本地排查。
  xcrun strip -S "$app/Contents/MacOS/Bro"
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '已生成 %s\n' "$app"
