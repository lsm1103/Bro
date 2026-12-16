#!/bin/bash
# 安装、检查或移除这一个本地市场。配置和缓存交给 Codex 自己维护。
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/Codex"
codex="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
if [[ ! -x "$codex" ]]; then
  codex="$(command -v codex || true)"
fi
if [[ -z "$codex" || ! -x /usr/bin/python3 ]]; then
  echo "需要本机 Codex 以及提供 Python 3 的 Xcode 命令行工具。" >&2
  exit 1
fi
source_path="$("$codex" plugin marketplace list --json | /usr/bin/python3 -I -c '
import json,sys
for item in json.load(sys.stdin)["marketplaces"]:
    if item["name"]=="bro-local":
        print(item["marketplaceSource"]["source"])
')"
previous=""
if [[ -n "$source_path" && "$source_path" != "$root" ]]; then
  if [[ "${1:-install}" != install ]] ||
    ! /usr/bin/python3 -I - "$source_path" "$root" <<'PY'
import json,pathlib,sys
def check(folder):
    base=pathlib.Path(folder)
    if not base.is_absolute() or base.is_symlink():
        return False
    marketplace=json.loads((base/'.agents/plugins/marketplace.json').read_text())
    entry=json.loads((base/'plugins/bro/plugin.json').read_text())
    return (marketplace.get('name')=='bro-local' and len(marketplace['plugins'])==1 and
            marketplace['plugins'][0]['name']=='bro' and marketplace['plugins'][0]['source']=={'source':'local','path':'./plugins/bro'} and
            entry['name']=='bro' and entry['author']['name']=='布洛' and entry['extensions']['com.openai']['interface']['displayName']=='布洛')
try:
    sys.exit(0 if all(check(p) for p in sys.argv[1:]) else 1)
except Exception:
    sys.exit(1)
PY
  then
    echo "已配置其他同名市场，无法核实原路径。保留原配置，请先检查布洛的安装位置。" >&2
    exit 1
  fi
  previous="$source_path"
fi
restore_marketplace() {
  if [[ -n "$previous" ]]; then
    "$codex" plugin marketplace remove bro-local >/dev/null 2>&1 || true
    if "$codex" plugin marketplace add "$previous" --json >/dev/null &&
       "$codex" plugin add bro@bro-local --json >/dev/null; then
      echo "新插件未安装，已恢复上一个布洛市场。" >&2
    else
      echo "恢复原市场遇到问题。原文件保留在 $previous" >&2
    fi
  fi
}
check_bro() {
  "$codex" plugin list --marketplace bro-local --json | /usr/bin/python3 -I -c '
import json,sys
row=next((p for p in json.load(sys.stdin)["installed"] if p["pluginId"]=="bro@bro-local"),None)
if not row or not row["enabled"]:
    print("布洛尚未启用。")
    sys.exit(1)
print("布洛 "+row["version"]+" 已安装并启用。")
'
}
case "${1:-install}" in
  install)
    if [[ -n "$previous" ]]; then
      echo "发现已有布洛插件，正在切换到新的本机安装目录。"
      "$codex" plugin marketplace remove bro-local >/dev/null
      trap restore_marketplace ERR
    fi
    if [[ -z "$source_path" || -n "$previous" ]]; then
      "$codex" plugin marketplace add "$root" --json >/dev/null
    fi
    "$codex" plugin add bro@bro-local --json >/dev/null
    check_bro
    trap - ERR
    ;;
  status)
    if [[ -z "$source_path" ]]; then echo "本机尚未添加布洛市场。"; exit 1; fi
    check_bro
    ;;
  remove)
    if [[ -z "$source_path" ]]; then echo "本机未配置此布洛市场。"; exit 0; fi
    if "$codex" plugin list --marketplace bro-local --json | /usr/bin/python3 -I -c '
import sys,json
sys.exit(not any(i["pluginId"]=="bro@bro-local" for i in json.load(sys.stdin)["installed"]))'; then
      "$codex" plugin remove bro@bro-local >/dev/null
    fi
    "$codex" plugin marketplace remove bro-local >/dev/null
    echo "已移除布洛插件和本地市场。客户端数据保留。"
    ;;
  *) echo "用法：bash Scripts/codex-plugin.sh [install|status|remove]" >&2; exit 2 ;;
esac
