#!/usr/bin/env python3
"""借助桌面版自带的命令行在临时配置中检查安装、技能、入口和三个实际页面。"""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BUNDLED = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
CLI = BUNDLED if Path(BUNDLED).is_file() else shutil.which("codex")
INSTALLER = ROOT / "Scripts/codex-plugin.sh"


def check():
    if not CLI:
        raise SystemExit("没有找到 Codex。")
    with tempfile.TemporaryDirectory(prefix="bro-check-") as temp:
        env = dict(os.environ, CODEX_HOME=temp)
        subprocess.run(["bash", INSTALLER,"install"], cwd=ROOT, env=env, check=True)
        with subprocess.Popen([CLI,"app-server"], cwd=temp, env=env, text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
            seq = 0

            def rpc(method,params=None,notify=False):
                nonlocal seq
                seq += 1
                data = {"method":method,"params":params or {}}
                if not notify:
                    data["id"] = seq
                print(json.dumps(data),file=proc.stdin,flush=True)
                if notify:
                    return
                for line in proc.stdout:
                    result = json.loads(line)
                    if result.get("id") == seq:
                        if "error" in result:
                            raise ValueError(method+" "+result["error"].get("message","调用未完成"))
                        return result["result"]
                raise RuntimeError("桌面服务提前退出。")

            def timeout(signum,frame):
                raise TimeoutError("本机服务未及时响应。")

            signal.signal(signal.SIGALRM,timeout)
            signal.alarm(35)
            try:
                rpc("initialize", {"clientInfo":{"name":"bro_verify","title":"布洛联调检查","version":"0.8.3"},
                                   "capabilities":{"experimentalApi":True}})
                rpc("initialized",notify=True)
                inventory = rpc("mcpServerStatus/list",{"serverName":"bro","detail":"full"})
                service = next(x for x in inventory["data"] if x["name"]=="bro")
                available = service["tools"]
                assert {"bro_ask","bro_session","bro_status","bro_finish","bro_relay","bro_open","bro_panel"} <= set(available)
                for tool in ("bro_manage","bro_inspect","bro_ui"):
                    assert available[tool]["_meta"]["ui"]["visibility"]==["app"]
                for tool,entry in (("bro_workspace","global"),("bro_thread","thread"),("bro_ask",None)):
                    meta = available[tool]["_meta"]
                    if entry:
                        assert meta["openai/ui"]["entrypoints"]==[{"type":entry}]
                    uri = meta["ui"]["resourceUri"]
                    resource = rpc("mcpServer/resource/read",{"server":"bro","uri":uri})["contents"][0]
                    assert resource["mimeType"]=="text/html;profile=mcp-app"
                    assert "ui/initialize" in resource["text"] and "%%" not in resource["text"]
                    assert ("bro_manage" in resource["text"]) == (tool=="bro_workspace")
                    assert resource["_meta"]["openai/ui"]["preferredDisplayMode"]==("fullscreen" if entry else "inline")
                    print(available[tool]["title"], "已读取", len(resource["text"]), "字符")
                skill_data = rpc("skills/list",{"cwds":[temp],"forceReload":True})
                assert any(s["name"]=="bro:bro" and s["enabled"] for d in skill_data["data"] for s in d["skills"])
                print("已发现技能 $bro:bro 和",len(available),"个布洛工具。")
            finally:
                signal.alarm(0)
                proc.stdin.close()
                try: proc.wait(timeout=3)
                except subprocess.TimeoutExpired: proc.terminate()
        subprocess.run(["bash", INSTALLER,"remove"], cwd=ROOT, env=env, check=True)


if __name__=="__main__":
    check()
