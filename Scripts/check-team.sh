#!/bin/bash
# 只查询本机主持的团队元数据，不读取成员问答、业务资料、私钥或邀请。
set -euo pipefail
cd "$(dirname "$0")/.."
support="$HOME/Library/Application Support"
root="$support/Bro"
if [[ ! -e "$root/Workspace" && ! -e "$root/Examples" && -d "$support/TongZhuo/Workspace" ]]; then
    root="$support/TongZhuo"
fi
db="$root/Workspace/Bro.sqlite3"
if [[ ! -f "$db" ]]; then db="$root/Workspace/TongZhuo.sqlite3"; fi
if [[ ! -f "$db" ]]; then echo '尚未创建个人工作区。' >&2; exit 1; fi
config="$(/usr/bin/sqlite3 -readonly "$db" "WITH state(v) AS (SELECT CAST(payload AS TEXT) FROM settings WHERE id='bro.lan.v1') SELECT json_object('name',v->>'$.identity.name','id',v->>'$.identity.teamID','address',v->>'$.address','port',v->>'$.port','pin',v->>'$.pin','visibility',v->>'$.visibility') FROM state WHERE v->>'$.identity.isHost'=1;")"
if [[ -z "$config" ]]; then echo '未找到本机主持的团队。' >&2; exit 1; fi
temporary="$(mktemp -d)"
trap 'rm -f "$temporary/probe"; rmdir "$temporary" 2>/dev/null || true' EXIT
swiftc -parse-as-library -swift-version 5 Sources/Bro/Team/Transport/*.swift Scripts/check-team.swift -o "$temporary/probe"
printf '%s' "$config" | "$temporary/probe"
