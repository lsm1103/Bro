#!/usr/bin/python3
"""只从随仓库分发的插件文件生成另外两个宿主需要的目录。"""
import json
import shutil
import sys
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "Codex/plugins/bro"
METADATA = json.loads((SOURCE / "plugin.json").read_text(encoding="utf-8"))


def write_json(dest, obj):
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def prepare(dest, host, display):
    claude = host == "claude"
    manifest = {key: METADATA[key] for key in ("name", "version", "description", "author")}
    if not claude:
        manifest["logo"] = "assets/logo.png"
    dest.mkdir(parents=True, exist_ok=False)
    write_json(dest / (".claude-plugin/plugin.json" if claude else "plugin.json"), manifest)
    (dest / "host.txt").write_text(host + "\n", encoding="utf-8")
    (dest / "assets").mkdir()
    for rel in ("server.py", "assets/glyph.png", "assets/logo.png"):
        shutil.copy2(SOURCE / rel, dest / rel)
    root = "$" + ("{CLAUDE_PLUGIN_ROOT}" if claude else "{PLUGIN_ROOT}")
    server = {"command": "/usr/bin/python3", "args": ["-I", "-B", "-u", root + "/server.py"]}
    write_json(dest / (".mcp.json" if claude else "mcp_config.json"), {"mcpServers": {"bro": server}})
    skill = (SOURCE / "skills/bro/SKILL.md").read_text(encoding="utf-8")
    skill = skill.split("用户要看本次协作时，")[0].replace("Codex", display)
    skill += ("用户要看本次协作时，调用 `bro_session`function raw() { [native code] }，只查询本对话返回过的 `session`。"
              "缺少本次标识时请用户在布洛客户端查看，不猜测或搜索其他对话。\n\n"
              "用户想管理团队、项目、知识、共享、读取记录或打开布洛时，使用 `bro_open` 打开客户端对应页面。"
              "入组、改名、授权、审核均由本人操作，不在聊天中索取或转发邀请码。\n")
    target = dest / "skills/bro/SKILL.md"
    target.parent.mkdir(parents=True)
    target.write_text(skill, encoding="utf-8")


def build(out):
    prepare(out / "Claude/plugins/bro", "claude", "Claude Code")
    write_json(out / "Claude/.claude-plugin/marketplace.json", {
        "name": "bro-local", "owner": {"name": "布洛"},
        "metadata": {"description": "从本机客户端安装布洛配套插件。"},
        "plugins": [{"name": "bro", "source": "./plugins/bro", "version": METADATA["version"],
                     "description": METADATA["description"]}]})
    prepare(out / "Antigravity/bro", "antigravity", "Antigravity")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("请指定一个新的输出目录。")
    build(Path(sys.argv[1]).resolve())
