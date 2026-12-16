#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
node -e 'if (Number(process.versions.node.split(".")[0]) < 22) {console.error("请先安装 Node.js 22 或更新版本。");process.exit(1)}'
base="$HOME/Library/Application Support/Bro"
dest="$base/Adapters"
previous="$HOME/Library/Application Support/TongZhuo/Adapters"
if [[ ! -e "$dest" && ! -L "$dest" && -x "$previous/node_modules/.bin/codex-acp" && -x "$previous/node_modules/.bin/claude-agent-acp" ]] &&
  sed 's/"bro-local-adapters"/"tongzhuo-local-adapters"/g' Adapters/package-lock.json | cmp -s - "$previous/package-lock.json"; then
  printf '%s\n' '布洛已识别旧版适配器，无需重新安装。'
  exit 0
fi
mkdir -p "$base"
if [[ -e "$dest" || -L "$dest" ]]; then
  if cmp -s Adapters/package-lock.json "$dest/package-lock.json" && [[ -x "$dest/node_modules/.bin/codex-acp" && -x "$dest/node_modules/.bin/claude-agent-acp" ]]; then
    printf '%s\n' '布洛的两个适配器已就绪。'
    exit 0
  fi
  printf '%s\n' '目标目录已有其他内容，为保护现有设置已停止。可在「我的 Agent」里单独选择适配器路径。' >&2
  exit 1
fi
stage=$(mktemp -d "$base/.install.XXXXXXXX")
cp Adapters/package*.json "$stage/"
npm ci --prefix "$stage" --ignore-scripts --omit=dev --no-audit --no-fund
test -x "$stage/node_modules/.bin/codex-acp"
test -x "$stage/node_modules/.bin/claude-agent-acp"
mv "$stage" "$dest"
printf '适配器已安装至 %s\n' "$dest"
