"""只发起版本握手，不创建会话，不向模型提问。"""
import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import tempfile
import time

installed = Path.home() / "Library/Application Support/Bro/Adapters/node_modules/.bin"
previous = Path.home() / "Library/Application Support/TongZhuo/Adapters/node_modules/.bin"
path = os.pathsep.join([str(installed), str(previous), os.environ["PATH"]])
handshake = {"jsonrpc":"2.0","id":1,"method":"initialize","params":{
    "protocolVersion":1,"clientInfo":{"name":"bro","version":"0.2.0"},
    "clientCapabilities":{"fs":{"readTextFile":False,"writeTextFile":False},"terminal":False}}}
errors = 0
for command in [["codex-acp"], ["claude-agent-acp"], ["agy","acp","--process-per-session","--sandbox","--disable-telemetry"]]:
    with tempfile.TemporaryDirectory() as home:
        name = command[0]
        if not shutil.which(name, path=path):
            print(name,"未安装")
            errors += 1
            continue
        proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                cwd=home, start_new_session=True,
                                env={"HOME":home, "TMPDIR":home, "PATH":path,"LANG":"zh_CN.UTF-8","INITIAL_AGENT_MODE":"read-only"})
        try:
            proc.stdin.write((json.dumps(handshake)+"\n").encode())
            proc.stdin.flush()
            until = time.monotonic()+18
            response = {}
            while time.monotonic() < until and select.select([proc.stdout], [], [], max(0,until-time.monotonic()))[0]:
                line = proc.stdout.readline()
                if not line: break
                msg = json.loads(line)
                if msg.get("id") == 1:
                    response = msg.get("result",{})
                    break
            if response.get("protocolVersion") != 1:
                print(name,"握手未通过")
                errors += 1
            else:
                print(name, "协议版本 1 握手通过", response.get("agentInfo",{}).get("version",""))
        finally:
            try:
                os.killpg(proc.pid,signal.SIGTERM)
                proc.wait(timeout=2)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid,signal.SIGKILL)
                proc.wait()
raise SystemExit(1 if errors else 0)
