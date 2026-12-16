#!/bin/bash
# 双击只为当前用户安装。保留旧工作区与团队配对，不会退出 Codex 或终止正在运行的客户端。
set -euo pipefail
umask 077
cd "$(dirname "$0")"
src="$PWD/布洛.app"
verify_only=false
if [[ "${1:-}" == "--verify-only" ]]; then
    if [[ -z "${CODEX_HOME:-}" || ! -f "$HOME/.bro-install-test" ]]; then
        echo "验证安装只在隔离目录中运行。" >&2
        exit 1
    fi
    verify_only=true
fi
if [[ ! -f "$src/Contents/MacOS/Bro" || ! -f Scripts/codex-plugin.sh || ! -d Codex/plugins/bro ]]; then
    echo "请完整解压团队内测包，保留安装程序旁的文件和目录。" >&2
    exit 1
fi
if [[ "$(uname -m)" != arm64 || "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]]; then
    echo "这一版面向 Apple 芯片和 macOS 14 或更新版本。" >&2
    exit 1
fi
if ! "$verify_only" && pgrep -u "$(id -u)" -x Bro >/dev/null; then
    echo "请在没有进行中咨询时退出布洛，再双击本安装程序。Codex 可以保持打开。"
    exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw "$src/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || "$(plutil -extract version raw Codex/plugins/bro/plugin.json)" != "$version" ]]; then
    echo "客户端与插件版本不一致，请使用同一个内测包。" >&2
    exit 1
fi
codesign --verify --strict "$src"
echo "正在安装布洛 $version 和本机 Codex 插件。"
base="$HOME/Library/Application Support/Bro"
dest="$HOME/Applications/布洛.app"
if [[ -L "$dest" || ( -e "$dest" && "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null || true)" != com.tongzhuo.workspace ) ]]; then
    echo "用户应用目录中有另一个同名文件，已停止。原文件不受影响。" >&2
    exit 1
fi
mkdir -p "$base/Plugins" "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.bro.install.XXXXXXXX")"
backup=""
rollback_app() {
    if [[ -n "$backup" && ! -e "$dest" && -d "$backup" ]]; then mv "$backup" "$dest"; fi
}
trap rollback_app EXIT
ditto "$src" "$stage/布洛.app"
codesign --verify --strict "$stage/布洛.app"
plugin="$base/Plugins/$version"
if [[ -e "$plugin" || -L "$plugin" ]]; then
    if [[ -L "$plugin" ]] || ! diff -qr -x '.DS_Store' -x '__pycache__' Codex "$plugin/Codex" >/dev/null 2>&1 ||
       ! cmp -s Scripts/codex-plugin.sh "$plugin/Scripts/codex-plugin.sh"; then
        plugin="$(mktemp -d "$base/Plugins/$version.XXXXXXXX")"
    fi
fi
if [[ ! -d "$plugin/Codex" ]]; then
    mkdir -p "$plugin/Scripts"
    ditto Codex "$plugin/Codex"
    cp Scripts/codex-plugin.sh "$plugin/Scripts/"
fi
bash "$plugin/Scripts/codex-plugin.sh" install
if [[ -d "$dest" ]]; then
    backup="$base/Plugins/旧客户端-$(date +%Y%m%d-%H%M%S)-$$.previous"
    mv "$dest" "$backup"
fi
mv "$stage/布洛.app" "$dest"
rmdir "$stage"
trap - EXIT
echo "已安装到 ${dest}。原有成员、授权及个人资料继续保存在本机。"
if "$verify_only"; then exit 0; fi
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
if ! command -v node >/dev/null; then
    for bin in "$HOME/.nvm/versions/node/"v*/bin "$HOME/.local/share/fnm/node-versions/"v*/installation/bin; do
        if [[ -x "$bin/node" ]] && "$bin/node" -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then
            export PATH="$bin:$PATH"
            break
        fi
    done
fi
if ! command -v codex-acp >/dev/null; then
    if ! command -v npm >/dev/null || ! bash Scripts/install-adapters.sh; then
        echo "未安装模型适配器。你仍可点名提问和手动回复，开启 AI 回答前请按模型连接说明完成安装和登录。"
    fi
fi
open "$dest" --args --bro-personal
echo "在 Codex 左栏打开「布洛」，首次连接时请在布洛窗口确认一次。无需重新加入已有团队。"
echo "如果当前左栏还没更新，请在方便时重新打开 Codex。"
