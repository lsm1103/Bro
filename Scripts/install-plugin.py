#!/usr/bin/python3
"""使用宿主自己的命令行安装布洛。只查看本机插件清单，不读取聊天、凭据和项目资料。"""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = Path.home() / "Library/Application Support/Bro/Plugins"
HOSTS = {"claude": "claude", "antigravity": "agy"}
EXPECTED = {"bro_status", "bro_open", "bro_ask", "bro_session", "bro_finish", "bro_relay"}


class InstallError(Exception):
    pass


def require(ok, message):
    if not ok:
        raise InstallError(message)


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def run(*cmd, parse=False):
    result = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if parse else None,
                            text=True, timeout=90, check=True)
    return json.loads(result.stdout) if parse else None


def verify_server(folder, host, version):
    """用刚安装的目录和清单做一次离线握手，不向工作区发请求。"""
    require((folder / "host.txt").read_text().strip() == host, "插件宿主标识不一致。")
    path = ".mcp.json" if host == "claude" else "mcp_config.json"
    config = load(folder / path)["mcpServers"]["bro"]
    root = "$" + ("{CLAUDE_PLUGIN_ROOT}" if host == "claude" else "{PLUGIN_ROOT}")
    require(config["command"] == "/usr/bin/python3" and config["args"] == ["-I","-B","-u",root+"/server.py"],
            "工具启动配置与安装包不匹配。")
    require((folder / "skills/bro/SKILL.md").is_file(), "未找到布洛技能。")
    messages = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion":"2025-06-18", "capabilities":{},
            "clientInfo":{"name":"bro-install","version":version}}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list"},
        {"id": 3, "method": "resources/list"}
    ]
    stream = "".join(json.dumps(dict(m, jsonrpc="2.0")) + "\n" for m in messages)
    proc = subprocess.run([config["command"], *[a.replace(root, str(folder)) for a in config["args"]]],
                          input=stream, text=True, stdout=subprocess.PIPE, check=True, timeout=15)
    results = {x["id"]: x["result"] for x in map(json.loads, proc.stdout.splitlines())}
    require(results[1]["serverInfo"]["version"] == version and
            {t["name"] for t in results[2]["tools"]} == EXPECTED and not results[3]["resources"],
            "插件版本或对外工具范围与安装包不符。")


def existing(folder, host):
    try:
        manifest = folder / (".claude-plugin/plugin.json" if host == "claude" else "plugin.json")
        meta = load(manifest)
        return (folder.is_absolute() and not folder.is_symlink() and meta["name"] == "bro"
                and meta["author"]["name"] == "布洛" and (folder / "host.txt").read_text().strip() == host)
    except (OSError, KeyError, ValueError):
        return False


def install_claude(src, version):
    market = src.parents[1]
    cli = HOSTS["claude"]
    run(cli, "plugin", "validate", str(market))
    run(cli, "plugin", "validate", str(src))
    entries = run(cli, "plugin", "marketplace", "list", "--json", parse=True)
    old = next((item for item in entries if item["name"] == "bro-local"), None)
    prev = None
    if old:
        prev = Path(old.get("path") or old.get("installLocation") or "")
        require(old.get("source") == "directory" and not prev.is_symlink() and
                (prev == market or BASE.resolve() in prev.resolve().parents)
                and existing(prev / "plugins/bro", "claude"), "已有其他同名市场，已保留，请先检查安装位置。")
        items = load(prev / ".claude-plugin/marketplace.json")["plugins"]
        require(len(items) == 1 and items[0]["name"] == "bro" and items[0]["source"] == "./plugins/bro",
                "已有市场包含其他插件，未更改。")
    changed = prev != market
    added = False
    if changed and prev:
        run(cli, "plugin", "marketplace", "remove", "bro-local")
    try:
        if changed:
            run(cli, "plugin", "marketplace", "add", str(market))
            added = True
        run(cli, "plugin", "install", "bro@bro-local", "--scope", "user")
        plugins = run(cli, "plugin", "list", "--json", parse=True)
        item = next((i for i in plugins if i["id"] == "bro@bro-local" and i.get("scope") == "user"), None)
        require(item and item.get("enabled") and item.get("version") == version,
                "请在 Claude Code 中检查布洛版本及启用状态。")
        installed = Path(item.get("readFromFolder") or item["installPath"])
        verify_copy(src, installed, "claude", version)
    except Exception:
        if added:
            run(cli, "plugin", "marketplace", "remove", "bro-local")
        if changed and prev:
            run(cli, "plugin", "marketplace", "add", str(prev))
            run(cli, "plugin", "install", "bro@bro-local", "--scope", "user")
        raise


def verify_copy(src, dest, host, version):
    require(dest.is_absolute() and existing(dest, host), "无法确认已安装的插件来源。")
    for file in src.rglob("*"):
        if file.is_file():
            other = dest / file.relative_to(src)
            require(other.is_file() and not other.is_symlink() and other.read_bytes() == file.read_bytes(),
                    "宿主安装的文件与内测包不一致。")
    verify_server(dest, host, version)


def install_agy(src, version):
    cli = HOSTS["antigravity"]
    run(cli, "plugin", "validate", str(src), "--strict")

    def installed():
        return next((i for i in run(cli, "plugin", "list", "--json", parse=True) if i["name"] == "bro"), None)

    old = installed()
    backup = None
    if old:
        previous = Path(old.get("path") or "")
        require(existing(previous, "antigravity") and Path.home().resolve() in previous.resolve().parents,
                "已安装其他同名插件，已保留原配置。")
        require(old.get("enabled"), "原来的布洛插件已停用，请先在 Antigravity 确认是否启用。")
        if old.get("version") == version:
            verify_copy(src, previous, "antigravity", version)
            return
        backup = Path(tempfile.mkdtemp(dir=BASE, prefix="旧版插件-")) / "bro"
        shutil.copytree(previous, backup, symlinks=True)
    try:
        run(cli, "plugin", "install", str(src))
        item = installed()
        require(item and item.get("enabled") and item.get("version") == version
                and "bro" in item.get("skills", []) and "bro" in item.get("mcpServers", []),
                "请在 Antigravity 中检查布洛插件及工具服务。")
        verify_copy(src, Path(item["path"]), "antigravity", version)
    except Exception:
        if backup:
            run(cli, "plugin", "install", str(backup))
        raise


def main(host, version):
    require(host in HOSTS and shutil.which(HOSTS[host]), "未找到对应宿主的命令行。")
    folder = ROOT / ("Claude/plugins/bro" if host == "claude" else "Antigravity/bro")
    verify_server(folder, host, version)
    (install_claude if host == "claude" else install_agy)(folder, version)
    print("已验证布洛技能和六个会话工具，未调用模型。")


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except InstallError as e:
        raise SystemExit(str(e))
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as e:
        raise SystemExit("宿主插件安装或校验未通过，请检查工具版本和安装位置。" + str(e))
