"""通过真实插件进程核对三个宿主的项目选择、同事目录和撤权。只连接测试专用的两份客户端。"""
from pathlib import Path
import signal
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).parent))
from paired_console import plugin, SERVER


def check(root):
    project = "版式检查"
    extra = "私人文稿"
    context = {"workspace": "personal"}
    with plugin(root / "0") as admin, plugin(root / "1") as person:
        initial = admin("bro_workspace")
        prior = initial["team"]["project"]
        peer = next(m for m in initial["team"]["members"] if not m["mine"])
        assert project not in str(person("bro_workspace")["projects"])
        origin = person("bro_workspace")["context"]
        fields = dict(project=project, members=peer["id"], revision="", confirmed="true")
        control = dict(context, context=initial["context"], op="projectMembers", fields=fields)
        person("bro_manage", dict(control, context=origin), denied=True)
        result = admin("bro_manage", control)
        selection = next(p for p in result["projects"] if p["name"] == project)
        assert selection["members"] == 2 and selection["team"]
        assert not selection["autoConsult"]
        admin("bro_manage", control, denied=True)
        for _ in range(100):
            directory = admin("bro_status", context, thread="新的项目测试会话")
            choices = [r for r in directory["roles"] if r.get("project") == project and r.get("contact")]
            if choices:
                break
            time.sleep(.025)
        assert len(choices) == 1
        person_row = next(m for m in directory["team"]["members"] if not m["mine"])
        assert person_row["online"] and set(person_row["canAskIn"]) == {project,prior}
        assert extra not in str(person("bro_workspace"))
        assert selection["revision"] not in str(directory)
        prior_id = next(r["id"] for r in directory["roles"] if r.get("contact") and r["project"] == prior)
        target = choices[0]["id"]
        assert prior_id != target

        subprocess.run([sys.executable, "-I", "-B", SERVER.parents[3] / "Scripts/prepare-plugins.py",
                        root / "plugins"], check=True)
        for file in (SERVER, root / "plugins/Claude/plugins/bro/server.py", root / "plugins/Antigravity/bro/server.py"):
            with plugin(root / "0", file) as call:
                args = dict(context, project=project, mode="direct", requestId="测试同一编号",
                            questions=[{"id":target, "question":"目录用哪套版式？"}])
                call("bro_ask", dict(args, project=prior), denied=True)
                call("bro_ask", dict(args, mode="auto"), denied=True)
                reply = call("bro_ask", args)
                receipt = (reply["session"], reply["turn"])
                deadline = time.monotonic() + 4
                while reply.get("pending"):
                    assert time.monotonic() < deadline, "本项目的答复未能按时送达"
                    time.sleep(.025)
                    reply = call("bro_session", dict(context, session=receipt[0], turn=receipt[1]))
                    assert (reply["session"], reply["turn"]) == receipt
                assert reply["project"] == project and reply["replies"][0]["text"] == "采用双栏。"
                assert call("bro_ask", args)["turn"] == reply["turn"]
                linked = call("bro_status", context)
                assert linked["project"] == project
                assert all(r["project"] == project for r in linked["roles"] if r.get("remote"))
                assert not any(r["id"] == prior_id for r in linked["roles"])

        fields.update(members="", revision=selection["revision"])
        updated = admin("bro_manage", control)
        page = next(p for p in updated["projects"] if p["name"] == project)
        assert page["members"] == 1 and page["team"]
        admin("bro_ask", dict(args, requestId="已移出"), thread="新的项目测试会话", denied=True)
        assert any(r["id"] == prior_id for r in admin("bro_status", context, thread="另一条未绑定的测试会话")["roles"])
        stop = dict(context, context=initial["context"], op="stopProject",
                    fields=dict(project=project, revision=page["revision"], confirmed="true"))
        closed = admin("bro_manage", stop)
        assert not next(p for p in closed["projects"] if p["name"] == project)["team"]
        assert closed["team"]["connected"]


if __name__ == "__main__":
    signal.alarm(25)
    check(Path(sys.argv[1]))
