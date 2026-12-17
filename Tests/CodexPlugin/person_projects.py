"""通过三份插件进程操作临时工作区，模拟两位没有互相绑定的项目成员。"""
from pathlib import Path
import json
import os
import signal
import sys
import time

sys.path.insert(0, str(Path(__file__).parent))
from paired_console import plugin


def wait_for(get, match):
    limit = time.monotonic() + 8
    while time.monotonic() < limit:
        item = get()
        if match(item):
            return item
        time.sleep(0.05)
    raise AssertionError("联系人或成员尚未同步")


def completed(client, receipt):
    if not receipt.get("pending"):
        return receipt
    query = dict(workspace="personal", session=receipt["session"], turn=receipt["turn"])
    return wait_for(lambda: client("bro_session", query), lambda row: not row.get("pending"))


def check(root):
    project = "图书借阅"
    with plugin(root / "0") as creator, plugin(root / "1") as editor, plugin(root / "2") as reader:
        left = creator("bro_workspace")
        right = editor("bro_workspace")
        assert right["consoleVersion"] == 8 and "team" not in right
        assert len(right["contacts"]) == 1 and right["contacts"][0]["name"] == "小齐"
        assert len(next(p for p in right["projects"] if p["name"] == project)["members"]) == 3
        assert len(right["personalFields"]) == 7
        assert {"current", "status", "automatic", "supported", "checked"} <= set(right["update"])
        assert not any(i["audience"] != "none" for i in right["personalFields"])

        def manage(call, ctx, op, **fields):
            return call("bro_manage", dict(workspace="personal", context=ctx["context"], op=op, fields=fields))

        editor("bro_manage", dict(workspace="personal", context=left["context"], op="personal",
                                  fields={"kind": "time", "audience": "all"}), denied=True)
        editor("bro_manage", dict(workspace="personal", context=right["context"], op="update",
                                  fields={"kind": "check", "address": "非发布源"}), denied=True)
        editor("bro_manage", dict(workspace="personal", context=right["context"], op="create",
                                  fields={"name": "旧管理操作"}), denied=True)
        manage(editor, right, "personal", kind="job", audience="selected",
               value="负责版本校对", members=left["profile"]["id"])
        page = manage(editor, right, "saveNote", title="图书馆说明", body="可借十七天。私人项目清单", project=project)
        assert "私人项目清单" not in str(page)
        doc = next(n for n in page["knowledge"] if n["title"] == "图书馆说明")
        assert doc["shareable"]
        shared = manage(editor, right, "share", id=doc["id"], version=doc["version"], project=project,
                        member="all", excerpt="可借十七天。")
        grant = next(x for x in shared["grants"] if x["document"] == doc["id"])
        assert grant["active"]
        # 直接断开创建者的局域网连接。两台成员机器没有私人绑定，仍可使用项目内的共享。
        manage(creator, left, "network", enabled="false")
        def offline(status):
            return not next(x for x in status["roles"] if x["name"] == "小齐")["online"]
        directory = wait_for(lambda: reader("bro_status"), offline)
        wait_for(lambda: editor("bro_status"), offline)
        target = next(x for x in directory["roles"] if x["name"] == "小林")
        assert not target["bound"] and not target["direct"] and project in target["canAskIn"]
        disconnected = reader("bro_workspace")
        member_rows = next(x for x in disconnected["projects"] if x["name"] == project)["members"]
        assert {m["name"] for m in member_rows if m["online"]} == {"小林", "小苏"}
        assert "负责版本校对" not in str(editor("bro_status"))
        ask = dict(workspace="personal", mode="direct", requestId="项目-一", project=project,
                   questions=[dict(id=target["id"], question="书可以借多久？")])
        answer = reader("bro_ask", ask)
        answer = completed(reader, answer)
        assert answer["replies"][0]["text"] == "可借十七天。"
        assert "私人项目清单" not in str(answer)
        assert not creator("bro_workspace")["audit"]
        manage(creator, left, "network", enabled="true")
        wait_for(lambda: editor("bro_status"), lambda status: not offline(status))
        wait_for(lambda: creator("bro_status"), lambda status: any(
            x["name"] == "小林" and x["direct"] for x in status["roles"]))
        person = creator("bro_ask", dict(workspace="personal", mode="direct", requestId="个人-二",
                                        questions=[dict(id=target["id"], question="你负责哪部分工作？")]))
        person = completed(creator, person)
        assert "负责版本校对" in person["replies"][0]["text"]
        assert "个人授权" in person["replies"][0]["teamSource"]
        audit = editor("bro_workspace")["audit"]
        assert len(audit) == 2 and all(i["direction"] == "in" for i in audit)
        assert {i["project"] for i in audit} == {"", project}
        assert reader("bro_session", dict(workspace="personal", session=answer["session"]))["turns"][0]["project"] == project
        updated = manage(editor, right, "personal", kind="job", audience="none", value="负责版本校对")
        assert next(x for x in updated["personalFields"] if x["id"] == "job")["audience"] == "none"
        second = "作图排期"
        manage(editor, right, "project", project=second)
        state = manage(editor, right, "invite", id=left["profile"]["id"], project=second)
        assert len(state["invitations"]) == 1
        req = wait_for(lambda: creator("bro_workspace"), lambda t: len(t["invitations"]) == 1)
        assert not any(p["name"] == second for p in req["projects"])
        manage(creator, left, "accept", id=req["invitations"][0]["id"])
        final = wait_for(lambda: editor("bro_workspace"), lambda t: any(
            p["name"] == second and len(p["members"]) == 2 for p in t["projects"]))
        assert next(p for p in final["projects"] if p["name"] == second)["mine"]
        # 名单先到，等双方完成新项目的连接同步后再发起咨询。
        ready = wait_for(lambda: editor("bro_status"), lambda status: any(
            x["name"] == "小齐" and second in x["canAskIn"] for x in status["roles"]))
        primary = next(x for x in ready["roles"] if x["name"] == "小齐")
        reply = editor("bro_ask", dict(workspace="personal", mode="direct", requestId="项目-三", project=second,
                                       questions=[dict(id=primary["id"], question="这份插图需要先确认吗？")]))
        reply = completed(editor, reply)
        assert reply["replies"] and reply["project"] == second
        sample = os.environ.get("BRO_PLUGIN_TEST_FIXTURE")
        if sample:
            with Path(sample).open("x", encoding="utf-8") as stream:
                json.dump(dict(workspace=editor("bro_workspace"), offline=disconnected, answer=answer,
                               thread=reader("bro_session", dict(workspace="personal", session=answer["session"])), invitations=req), stream, ensure_ascii=False)
        remaining = manage(editor, right, "revokeShare", id=grant["id"])
        assert not next(x for x in remaining["grants"] if x["id"] == grant["id"])["active"]


if __name__ == "__main__":
    signal.alarm(45)
    check(Path(sys.argv[1]))
