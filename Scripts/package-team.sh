#!/bin/bash
# 只从明确列出的项目文件打包，不从用户资料库或开发缓存复制任何内容。
set -euo pipefail
cd "$(dirname "$0")/.."
output="${BRO_BUILD_DIR:-$PWD/Build}"
app="$output/布洛.app"
codesign --verify --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
plugin="$(plutil -extract version raw Codex/plugins/bro/plugin.json)"
if [[ "$version" != "$plugin" || ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "客户端与配套插件的版本不一致，请先重新编译。" >&2
    exit 1
fi
work="$(mktemp -d "$PWD/.build/ship.XXXXXX")"
trap 'if [[ "$work" == "$PWD"/.build/ship.?????? ]]; then rm -rf "$work"; fi' EXIT
name="布洛-$version-团队内测"
bundle="$work/$name"
plug="$work/布洛-Codex插件"
source="$work/布洛-源码"
mkdir -p "$bundle/Scripts" "$bundle/Adapters" "$plug/Scripts" "$source/Bro.xcodeproj/xcshareddata/xcschemes" "$work/result"
cp -R "$app" "$bundle/"
dist_app="$bundle/布洛.app"
dist_bin="$dist_app/Contents/MacOS/Bro"
# 兼容首次内测时已运行的本机临时签名版本。只处理本次分发副本，保留正式签名。
if LC_ALL=C grep -aFq '/Users/' "$dist_bin"; then
    signature="$(codesign -dv "$dist_app" 2>&1)"
    if ! grep -q '^Signature=adhoc$' <<< "$signature"; then
        echo "分发程序还含本机编译路径，请先去除调试符号再进行开发者签名。" >&2
        exit 1
    fi
    codesign --remove-signature "$dist_app"
    xcrun strip -S "$dist_bin"
    codesign --force --sign - "$dist_app"
fi
if LC_ALL=C grep -aFq '/Users/' "$dist_bin"; then
    echo "分发程序仍含本机路径，已停止打包。" >&2
    exit 1
fi
codesign --verify --strict "$dist_app"
cp -R Codex "$bundle/"
/usr/bin/python3 -I -B Scripts/prepare-plugins.py "$bundle"
cp Adapters/package*.json "$bundle/Adapters/"
cp Scripts/{install-adapters.sh,codex-plugin.sh,install-plugin.py} "$bundle/Scripts/"
cp Scripts/安装布洛.command "$bundle/安装布洛.command"
chmod +x "$bundle/安装布洛.command"
cp Docs/两台Mac快速上手.md "$bundle/先读我.txt"
cp Docs/ACP.md "$bundle/模型连接说明.txt"
cp -R Codex "$plug/"
cp Scripts/codex-plugin.sh "$plug/Scripts/"
cp Docs/两台Mac快速上手.md "$plug/先读我.txt"
cp -R Sources Scripts Resources Tests Docs Codex "$source/"
mkdir -p "$source/Adapters"
cp Adapters/package*.json "$source/Adapters/"
cp Package.swift README.md .gitignore "$source/"
if [[ -f install.md ]]; then cp install.md "$source/"; fi
cp Bro.xcodeproj/project.pbxproj "$source/Bro.xcodeproj/"
cp Bro.xcodeproj/xcshareddata/xcschemes/*.xcscheme "$source/Bro.xcodeproj/xcshareddata/xcschemes/"
# 给中文文件名标记 UTF-8，让系统解压工具与其他 ZIP 读取器得到相同的路径和执行权限。
archive_folder() {
    /usr/bin/python3 -I -B - "$1" "$2" <<'PY'
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import sys

root = Path(sys.argv[1])
with ZipFile(sys.argv[2], "x", compression=ZIP_DEFLATED) as archive:
    for item in [root, *sorted(root.rglob("*"))]:
        if item.is_symlink() or not (item.is_dir() or item.is_file()):
            raise SystemExit("分发副本里包含不支持的文件。")
        archive.write(item, arcname=item.relative_to(root.parent))
PY
}
for folder in "$bundle" "$plug" "$source"; do
    find "$folder" -type f \( -name .DS_Store -o -name '*.pyc' -o -name '*.xcuserstate' \) -delete
    if [[ -n "$(find "$folder" \( -type l -o -name '*.key' -o -name '*.sqlite*' -o -name '*.jsonl' -o -name '*.pem' -o -name '*.sock' -o -name '.env*' -o -name 'xcuserdata' -o -name 'node_modules' \) -print -quit)" ]]; then
        echo "发现不可分发的内容，打包已停止。" >&2
        exit 1
    fi
    archive_folder "$folder" "$work/result/$(basename "$folder").zip"
done
archive_folder "$dist_app" "$work/result/布洛-macOS-arm64.zip"
cp "$work/result/$name.zip" "$work/result/Bro-$version-macOS-arm64.zip"
for file in "$work/result/"*.zip; do
    unzip -tq "$file" >/dev/null
done
ditto -x -k "$work/result/$name.zip" "$work/test"
codesign --verify --strict "$work/test/$name/布洛.app"
test -f "$work/test/$name/Codex/.agents/plugins/marketplace.json"
cmp "$dist_bin" "$work/test/$name/布洛.app/Contents/MacOS/Bro"
(
    cd "$work/result"
    shasum -a 256 *.zip > SHA256SUMS.txt
)
mv "$work/result/"* "$output/"
echo "已生成并检查 $output/$name.zip、独立客户端、插件和源码包。"
