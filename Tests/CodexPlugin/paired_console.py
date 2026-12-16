"""由 PairedPluginTests 启动。只连接该用例独占的两份临时服务。"""
import contextlib
import itertools
import json
import os
import signal
import subprocess
import time
import sys
from pathlib import Path

SERVER = Path(__file__).resolve().parents[2] / "Codex/plugins/bro/server.py"


@contextlib.contextmanager
def plugin(home, server=SERVER):
    assert home.parent.parent == Path("/tmp") and home.parent.name.startswith("bro-")
    assert (home / "Library/Application Support/Bro/Bridge/bro.sock").is_socket()
    env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "LANG": "zh_CN.UTF-8"}
    process = subprocess.Popen(
        [sys.executable, "-I", "-B", "-u", server],
        cwd=server.parent, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        text=True, encoding="utf-8"
    )
    seq = itertools.count(1)

    def rpc(method, params, notify=False):
        packet = {"jsonrpc": "2.0", "method": method, "params": params}
        if not notify:
            packet["id"] = next(seq)
        print(json.dumps(packet), file=process.stdin, flush=True)
        if not notify:
            result = json.loads(process.stdout.readline())
            assert result["id"] == packet["id"] and "error" not in result
            return result["result"]

    def call(name, args=None, thread="虚构会话一号-绘本组", denied=False):
        result = rpc("tools/call", {"name": name, "arguments": args or {}, "_meta": {"threadId": thread}})
        assert result.get("isError", False) == denied, (name, "工具返回状态不符合预期")
        if denied:
            return
        if name in ("bro_workspace", "bro_thread", "bro_inspect", "bro_manage"):
            assert "structuredContent" not in result
            assert len(result["content"]) == 1 and result["content"][0]["text"] in ("布洛", "布洛页面已响应")
            return result["_meta"]["bro"]
        return result["structuredContent"]

    try:
        hello = rpc("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": "bro", "version": "1"}})
        assert hello["serverInfo"]["name"] == "bro"
        rpc("notifications/initialized", {}, True)
        yield call
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        process.stdout.close()


def check(root):
    with plugin(root / "0") as ask, plugin(root / "1") as reply:
        workspace = {"workspace": "personal"}
        a, b = ask("bro_workspace"), reply("bro_workspace")
        assert a["team"]["name"] == b["team"]["name"] == "绘本验收组"
        assert a["team"]["me"] == "提问人" and b["team"]["me"] == "回答人"
        assert a["context"] != b["context"]
        status = ask("bro_status", workspace)
        assert status["team"]["connected"] and status["threadLinked"]
        peers = sorted((r for r in status["roles"] if r.get("remote")), key=lambda r: r["name"])
        assert [p["name"] for p in peers] == ["回答人", "评审人"] and all(p["contact"] for p in peers)
        project = status["team"]["project"]

        def direct(key, question):
            args = dict(workspace, project=project, mode="direct", requestId=key,
                        questions=[{"id": peers[0]["id"], "question": question}])
            result = ask("bro_ask", args)
            if key == "one":
                assert result["pending"] and result["delivery"] == "pending" and not result["replies"]
            for _ in range(100):
                if not result.get("pending"):
                    return result
                time.sleep(.03)
                result = ask("bro_session", dict(workspace, session=result["session"], turn=result["turn"]))
            raise AssertionError("未收到后台答复")

        def manage(op, **fields):
            return reply("bro_manage", dict(workspace, context=b["context"], op=op, fields=fields))

        first = direct("one", "怎样让归还日期更容易看到？")
        assert first["replies"][0]["teamSource"] == "项目 AI · 工作建议"
        assert "归还按钮" in first["replies"][0]["text"]
        note = manage("saveNote", title="绘本借期", body="借期为十七天。仅限个人的备注。", project=project)["knowledge"][0]
        granted = manage("share", id=note["id"], version=note["version"], member="all", excerpt="借期为十七天。")
        grant = next(row for row in granted["grants"] if row["type"] == "share")
        assert grant["active"] and grant["member"] == "all"
        question = "几天之内要还书？"
        second = direct("two", question)
        assert second["session"] == first["session"] and second["turn"] != first["turn"]
        assert second["replies"][0]["text"] == "请在十七天内还书。"
        assert second["replies"][0]["teamSource"] == "项目 AI · 已共享知识"
        assert direct("two", question)["turn"] == second["turn"]
        assert not ask("bro_thread", thread="虚构会话二号-绘本组")["turns"]
        ask("bro_session", dict(workspace, session=first["session"]), thread="虚构会话二号-绘本组", denied=True)
        assert len(ask("bro_session", dict(workspace, session=first["session"]))["turns"]) == 2

        owner = reply("bro_workspace")
        item = next(row for row in owner["audit"] if row["question"] == question)
        assert item["direction"] == "in" and item["read"]
        detail = reply("bro_inspect", dict(workspace, context=b["context"], op="detail",
                                          fields={"kind": "in", "id": item["id"]}))
        assert detail["catalog"] == ["绘本借期"] and detail["material"] == "借期为十七天。"
        assert detail["answer"] == second["replies"][0]["text"]
        revoked = manage("revokeShare", id=grant["id"])
        assert not any(row["active"] for row in revoked["grants"])
        third = direct("three", "归还入口上还可以怎么提示？")
        assert third["replies"][0]["teamSource"] == "项目 AI · 工作建议"
        assert "十七天" not in str(third)
        public = str([first, second, third, ask("bro_status", workspace), reply("bro_status", workspace)])
        for private in ("仅限个人的备注", "绘本借期", b["context"], grant["id"], "BRO4-"):
            assert private not in public

        # 同一对话由点名转自主咨询和多人讨论。自动咨询需要单独开启，所有远端回复只给主持人。
        topic = "页面上怎样提示归还日期？"
        questions = [{"id": p["id"], "question": topic} for p in peers]
        auto = dict(workspace, project=project, mode="auto", requestId="four", questions=questions[:1])
        ask("bro_ask", auto, denied=True)
        changed = ask("bro_manage", dict(workspace, op="auto", context=a["context"], fields={"enabled": "true"}))
        assert changed["team"]["autoConsult"]
        fourth = ask("bro_ask", auto)
        assert len(fourth["replies"]) == 1 and fourth["session"] == first["session"]
        result = ask("bro_ask", dict(auto, mode="discuss", requestId="five", questions=questions))
        assert len(result["replies"]) == 2 and result["session"] == first["session"]
        assert all(row["audience"] == "host" for row in result["replies"])
        assert {row["id"] for row in result["replies"]} == {p["id"] for p in peers}
        conclusion = "同时展示到期日和可选的日历提醒。"
        ask("bro_finish", dict(workspace, session=result["session"], turn=result["turn"], conclusion=conclusion))
        turns = ask("bro_thread")["turns"]
        assert [t["mode"] for t in turns] == ["direct", "direct", "direct", "auto", "discuss"]
        assert turns[-1]["conclusion"] == conclusion
        assert not ask("bro_thread", thread="虚构会话二号-绘本组")["turns"]

        # 三个宿主用同一个布洛，但同名会话和会话凭据不能跨宿主访问。
        script = SERVER.parents[3] / "Scripts/prepare-plugins.py"
        subprocess.run([sys.executable, "-I", "-B", script, root / "plugins"], check=True)
        sessions = [first["session"]]
        for path in ("Claude/plugins/bro/server.py", "Antigravity/bro/server.py"):
            with plugin(root / "0", root / "plugins" / path) as other:
                directory = other("bro_status", workspace)
                assert directory["team"]["project"] == project
                assert "session" not in directory
                other("bro_manage", {"op": "state"}, denied=True)
                other("bro_workspace", denied=True)
                for session in sessions:
                    other("bro_session", dict(workspace, session=session), denied=True)
                result = other("bro_ask", dict(auto, mode="direct", requestId="one"))
                assert result["session"] not in sessions and result["replies"][0]["text"]
                sessions.append(result["session"])
                ask("bro_session", dict(workspace, session=result["session"]), denied=True)
                assert len(other("bro_session", dict(workspace, session=result["session"]))["turns"]) == 1


if __name__ == "__main__":
    signal.alarm(22)
    check(Path(sys.argv[1]))
