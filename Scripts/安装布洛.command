#!/bin/bash
# 双击只为当前用户安装。保留旧工作区和配对，不会退出 Codex 或终止正在运行的客户端。
set -euo pipefail
umask 077
cd "$(dirname "$0")"
src="$PWD/布洛.app"
host=codex
export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
verify_only=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --verify-only) verify_only=true; shift ;;
        --host) host="${2:-}"; shift; if [[ $# -gt 0 ]]; then shift; fi ;;
        *) echo "用法为 bash 安装布洛.command --host codex、claude 或 antigravity。" >&2; exit 2 ;;
    esac
done
case "$host" in
    codex) name="Codex"; adapter=codex-acp ;;
    claude) name="Claude Code"; adapter=claude-agent-acp ;;
    antigravity) name=Antigravity; adapter=agy ;;
    *) echo "安装目标须为 codex、claude 或 antigravity。" >&2; exit 2 ;;
esac
if "$verify_only"; then
    if [[ -z "${CODEX_HOME:-}" || ! -f "$HOME/.bro-install-test" ]]; then
        echo "验证安装只在隔离目录中运行。" >&2
        exit 1
    fi
fi
if [[ ! -f "$src/Contents/MacOS/Bro" || ! -f Scripts/codex-plugin.sh || ! -d Codex/plugins/bro || ! -d Claude || ! -d Antigravity ]]; then
    echo "请完整解压布洛内测包，保留安装程序旁的文件和目录。" >&2
    exit 1
fi
if ! /usr/bin/python3 -I -B -c 'import sys; assert sys.version_info >= (3, 9)' 2>/dev/null; then
    echo "请先安装或更新 Xcode 命令行工具，需要系统 Python 3.9 或更高版本。" >&2
    exit 1
fi
if { [[ "$host" == claude ]] && ! command -v claude >/dev/null; } ||
   { [[ "$host" == antigravity ]] && ! command -v agy >/dev/null; }; then
    echo "请先安装 $name 的命令行工具并加入 PATH。" >&2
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
echo "正在安装布洛 $version 和本机 $name 插件。"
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
    if [[ "$stage" == "$HOME"/Applications/.bro.install.???????? ]]; then rm -rf "$stage"; fi
}
trap rollback_app EXIT
ditto "$src" "$stage/布洛.app"
codesign --verify --strict "$stage/布洛.app"
plugin="$base/Plugins/$version"
if [[ -e "$plugin" || -L "$plugin" ]]; then
    if [[ -L "$plugin" ]] || ! diff -qr -x '.DS_Store' -x '__pycache__' Codex "$plugin/Codex" >/dev/null 2>&1 ||
       ! diff -qr -x '.DS_Store' -x '__pycache__' Claude "$plugin/Claude" >/dev/null 2>&1 ||
       ! diff -qr -x '.DS_Store' -x '__pycache__' Antigravity "$plugin/Antigravity" >/dev/null 2>&1 ||
       ! cmp -s Scripts/codex-plugin.sh "$plugin/Scripts/codex-plugin.sh" ||
       ! cmp -s Scripts/install-plugin.py "$plugin/Scripts/install-plugin.py"; then
        plugin="$(mktemp -d "$base/Plugins/$version.XXXXXXXX")"
    fi
fi
if [[ ! -d "$plugin/Codex" ]]; then
    mkdir -p "$plugin/Scripts"
    ditto Codex "$plugin/Codex"
    ditto Claude "$plugin/Claude"
    ditto Antigravity "$plugin/Antigravity"
    cp Scripts/{codex-plugin.sh,install-plugin.py} "$plugin/Scripts/"
fi
if [[ "$host" == codex ]]; then
    bash "$plugin/Scripts/codex-plugin.sh" install
else
    /usr/bin/python3 -I -B "$plugin/Scripts/install-plugin.py" "$host" "$version"
fi
if [[ -d "$dest" ]]; then
    backup="$base/Plugins/旧客户端-$(date +%Y%m%d-%H%M%S)-$$.previous"
    mv "$dest" "$backup"
fi
mv "$stage/布洛.app" "$dest"
rmdir "$stage"
trap - EXIT
echo "已安装到 ${dest}。原有成员、授权及个人资料继续保存在本机。"
if "$verify_only"; then exit 0; fi
if ! command -v node >/dev/null; then
    for bin in "$HOME/.nvm/versions/node/"v*/bin "$HOME/.local/share/fnm/node-versions/"v*/installation/bin; do
        if [[ -x "$bin/node" ]] && "$bin/node" -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then
            export PATH="$bin:$PATH"
            break
        fi
    done
fi
if [[ "$host" != antigravity ]] && ! command -v "$adapter" >/dev/null; then
    if ! command -v npm >/dev/null || ! bash Scripts/install-adapters.sh; then
        echo "未安装模型适配器。你仍可点名提问和手动回复，开启 AI 回答前请按模型连接说明完成安装和登录。"
    fi
fi
open "$dest" --args --bro-personal --bro-setup "$host"
echo "在布洛窗口确认允许 $name 连接。首次使用时设置名字，在「联系人」核对号码，再从「我的项目」邀请对方。原有项目无需重新申请。"
if [[ "$host" == codex ]]; then echo "在 Codex 左栏打开「布洛」。如果左栏还没更新，请在方便时重新打开 Codex。"; fi
echo "打开 $name 的新会话，输入「用布洛看看谁在线」。"
